//! ADR-048 A42 point 4, through what the service calls: a location's folders are on its drive's own
//! mount, and AddLocation writes to no other. The mounts are made in a mount namespace of the test's
//! own, by a child of the test run. A host that gives it none has the walk's own test in `ruya-fs`
//! (`a_walk_does_not_cross_...`), and this one is not run there, unless [`REQUIRED`] is set: then it
//! fails. `scripts/ci-services-linux.sh` (before every push) sets it. GitHub's job does not:
//! its Ubuntu 24.04 lets no unprivileged program without an AppArmor profile use a user namespace. Here
//! and not in `src`: the owner of the collection starts no program (`lint-private-state.ps1`).
#![cfg(target_os = "linux")]

use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;

use ruya_fd_door::open::ViewOpener;
use ruya_fs::Dir;
use ruya_gamedata::art::ArtStore;
use ruya_gamedata::collection::{Collection, Shared};
use ruya_gamedata::fsio::{CollectionDir, StateDir, StateStore};
use ruya_gamedata::index::{Index, INDEX_FILE};
use ruya_gamedata::jobs::{Jobs, JOBS_FILE, JOBS_FORMAT};
use ruya_gamedata::location_changes::{add, candidate};
use ruya_gamedata::locations::{look, DriveSource, EntryDoors, OpenDrive, HOME, MARKER};
use ruya_gamedata::manage::delete;
use ruya_gamedata::room::{need, Disk, CONSOLE};
use ruya_gamedata::status::Status;
use ruya_gamedata::volume::Volume;
use ruya_jobs::table::TableFile;
use ruya_systems::Systems;

/// Set in the child: the folder of the drive that is another mount.
const MOUNTED: &str = "RUYA_TEST_MOUNTED";
/// Set where the test must be able to run.
const REQUIRED: &str = "RUYA_REQUIRE_MOUNT_TESTS";
const PLACE: &str = "00000000000000000000000000000abc";
const GAME: &str = "00000000000000000000000000000002";
const MEDIA: &str = "/run/media/ruya-shell";

/// Folders of `media` as drives, by their real mounts.
struct Folders {
    media: PathBuf,
}

impl DriveSource for Folders {
    fn open(&self, folder: &str) -> io::Result<OpenDrive> {
        let root = Dir::open(&self.media.join(folder))?;
        Ok(OpenDrive {
            mount: root.unique_mount_id()?,
            read_only: false,
            disk: Disk {
                block: root.space()?.block,
                largest_file: u64::MAX,
            },
            root,
        })
    }
}

/// `RuyaOS/ROMs` with the location's marker and its game, in `drive`.
fn fill(drive: &Path) {
    let home = drive.join(HOME);
    let set = home.join("nes").join(GAME);
    std::fs::create_dir_all(&set).unwrap();
    std::fs::write(set.join("a.nes"), "hello").unwrap();
    let marker = format!(r#"{{"version": 1, "id": "{PLACE}"}}"#);
    std::fs::write(home.join(MARKER), marker).unwrap();
}

fn systems() -> Systems {
    let table =
        "[[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\nextensions = [\"nes\"]\n";
    Systems::parse(table).unwrap()
}

fn stick() -> Volume {
    Volume {
        id: "sdb1".into(),
        fs_uuid: "6257-3969".into(),
        size: 0,
        label: "STICK".into(),
        filesystem: "exfat".into(),
        removable: true,
        mounted: true,
        read_only: false,
        mount_point: format!("{MEDIA}/STICK"),
    }
}

fn collection() -> Shared {
    let sha1 = "0".repeat(40);
    let index = format!(
        r#"{{"locations": [{{"id": "{PLACE}", "name": "STICK", "fs_uuid": "6257-3969"}}],
        "version": 1, "entries": [{{"location": "{PLACE}", "id": "{GAME}", "system": "nes",
        "title": "A", "added": 1, "discs": 1,
        "members": [{{"name": "a.nes", "size": 5, "sha1": "{sha1}"}}]}}]}}"#
    );
    let (index, left_out) = Index::parse(&index, &systems()).unwrap();
    assert!(left_out.is_empty(), "{left_out:?}");
    let shared = Shared::new(Collection::new(systems(), Ok(index)));
    let seen = shared.change_presence(|p| p.see(&[stick()], Path::new(MEDIA)));
    assert!(seen.is_ok());
    shared
}

fn attached(shared: &Shared) -> bool {
    shared.read().unwrap().presence().at(PLACE).is_some()
}

/// In the child: the game opens, and once `folder` is another mount, with the same files on it, it
/// does not, and a service that looks for the location then does not find it.
fn refused_with(folder: &str) {
    let tmp = tempfile::tempdir().unwrap();
    let media = tmp.path().to_path_buf();
    fill(&media.join("STICK"));
    fill(&media.join("OTHER"));
    let doors = EntryDoors {
        view: Arc::new(ViewOpener::new(&media)),
        drives: Folders {
            media: media.clone(),
        },
    };
    let mut store = StateDir::open(tmp.path()).unwrap();
    let shared = collection();
    look(&shared, &doors.drives, &mut store, &|_| ());
    assert!(attached(&shared));
    let opened = shared.open_entry(&doors, GAME, None).map(|fds| fds.len());
    assert_eq!(opened, Ok(1), "all on one mount");

    bind(&media, folder);
    let opened = shared.open_entry(&doors, GAME, None).map(|fds| fds.len());
    assert_eq!(opened, Err(Status::Failed), "a member below another mount");
    let again = collection();
    look(&again, &doors.drives, &mut store, &|_| ());
    assert!(!attached(&again), "the marker below another mount");
    not_added(folder);
    let nes = format!("{HOME}/nes");
    for folder in [folder, &nes, &format!("{nes}/{GAME}")] {
        not_deleted(folder);
    }
}

/// A Delete of the game works, and once `folder` is another mount it does not, and touches neither.
fn not_deleted(folder: &str) {
    for mounted in [false, true] {
        let tmp = tempfile::tempdir().unwrap();
        let [media, state, inside] =
            ["media", "state", "collection"].map(|name| tmp.path().join(name));
        fill(&media.join("STICK"));
        fill(&media.join("OTHER"));
        std::fs::create_dir_all(&state).unwrap();
        std::fs::create_dir_all(&inside).unwrap();
        let drives = Folders {
            media: media.clone(),
        };
        let shared = collection();
        let mut store = StateDir::open(&state).unwrap();
        look(&shared, &drives, &mut store, &|_| ());
        assert!(attached(&shared));
        if mounted {
            bind(&media, folder);
        }
        let mut fs = CollectionDir::open(&inside).unwrap();
        let art = ArtStore::new(&state.join("art"), &state.join("art"));
        let ids = [GAME.to_owned()];
        let deleted = delete(&shared, &mut fs, &drives, &mut store, &art, &ids);
        let want = if mounted {
            Err(Status::Failed)
        } else {
            Ok(ids.to_vec())
        };
        assert_eq!(deleted, want, "{folder}");
        if mounted {
            unmount(&media.join("STICK").join(folder));
        }
        let game = |drive: &str| {
            let set = media.join(drive).join(HOME).join("nes").join(GAME);
            set.join("a.nes").exists()
        };
        assert_eq!((game("STICK"), game("OTHER")), (mounted, true), "{folder}");
    }
}

fn unmount(at: &Path) {
    let done = Command::new("umount").arg(at).status();
    assert!(done.unwrap().success());
}

/// AddLocation of a drive with an empty `RuyaOS/ROMs` works, and with `folder` another mount it does
/// not and writes to neither.
fn not_added(folder: &str) {
    for mounted in [false, true] {
        let tmp = tempfile::tempdir().unwrap();
        let (media, state) = (tmp.path().join("media"), tmp.path().join("state"));
        std::fs::create_dir_all(&state).unwrap();
        for drive in ["STICK", "OTHER"] {
            std::fs::create_dir_all(media.join(drive).join(HOME)).unwrap();
        }
        if mounted {
            bind(&media, folder);
        }
        let shared = Shared::new(Collection::new(systems(), Ok(Index::default())));
        let volumes = [stick()];
        let seen = shared.change_presence(|p| p.see(&volumes, Path::new(MEDIA)));
        assert!(seen.is_ok());
        let table = TableFile::new(state.join(JOBS_FILE), JOBS_FORMAT);
        let added = add(
            &shared,
            &Jobs::load(table, 0),
            &Folders {
                media: media.clone(),
            },
            &mut StateDir::open(&state).unwrap(),
            &candidate(&volumes, Path::new(MEDIA), "sdb1").unwrap(),
            &mut |_, _, _| panic!("there is nothing to check"),
        );
        assert_eq!(
            added.map(|_| ()),
            if mounted { Err(Status::Failed) } else { Ok(()) }
        );
        assert_eq!(state.join(INDEX_FILE).exists(), !mounted);
        let marker = |drive: &str| media.join(drive).join(HOME).join(MARKER).exists();
        assert_eq!((marker("STICK"), marker("OTHER")), (!mounted, false));
    }
}

/// The state folder, and how often the drive had emptied its write cache at each index write and at the last
/// write of the plan.
struct Counted<'a> {
    dir: StateDir,
    flushes: &'a dyn Fn() -> u64,
    at_index: Vec<u64>,
    at_plan: u64,
}

impl StateStore for Counted<'_> {
    fn write_index(&mut self, text: &str) -> io::Result<()> {
        self.at_index.push((self.flushes)());
        self.dir.write_index(text)
    }
    fn write_pending(&mut self, text: &str) -> io::Result<()> {
        self.at_plan = (self.flushes)();
        self.dir.write_pending(text)
    }
    fn read_pending(&self) -> io::Result<Option<String>> {
        self.dir.read_pending()
    }
    fn read_index(&self) -> io::Result<Option<String>> {
        self.dir.read_index()
    }
    fn flush(&mut self) -> io::Result<()> {
        self.dir.flush()
    }
}

fn run(program: &str, args: &[&str]) -> Option<String> {
    let out = Command::new(program).args(args).output().ok()?;
    let said = String::from_utf8_lossy(&out.stdout).trim().to_owned();
    out.status.success().then_some(said)
}

/// ADR-048 A42 point 8: a rename on a drive has left the drive's own write cache before the index is
/// written, and a removal before the plan drops it; `syncfs` alone does not do that on FAT and exFAT. On a
/// loop device, which has such a cache and counts its flushes. Only root can make one: not run for anybody
/// else, nor without the program that makes the file system.
#[test]
fn a_drive_empties_its_write_cache_before_the_index_and_the_plan() {
    for make in ["mkfs.vfat", "mkfs.exfat"] {
        let tmp = tempfile::tempdir().unwrap();
        let [image, media, state, inside] =
            ["image", "media", "state", "collection"].map(|name| tmp.path().join(name));
        let stick = media.join("STICK");
        for dir in [&stick, &state, &inside] {
            std::fs::create_dir_all(dir).unwrap();
        }
        let file = std::fs::File::create(&image).unwrap();
        file.set_len(64 << 20).unwrap();
        let (image, at) = (image.to_str().unwrap(), stick.to_str().unwrap());
        let device = run(make, &[image]).and_then(|_| run("losetup", &["-f", "--show", image]));
        let Some(device) = device else {
            eprintln!("{make}: no such loop device can be made here: not run");
            continue;
        };
        // Removed with the mount, or now when there is none.
        let mounted = run("mount", &[&device, at]);
        run("losetup", &["-d", &device]);
        if mounted.is_none() {
            eprintln!("{make}: not mounted here: not run");
            continue;
        }
        let stat = format!("/sys/block/{}/stat", device.trim_start_matches("/dev/"));
        // The flush requests that were completed.
        let flushes = || {
            let stat = std::fs::read_to_string(&stat).unwrap();
            stat.split_whitespace().nth(15).unwrap().parse().unwrap()
        };
        let counts = std::panic::catch_unwind(|| {
            fill(&stick);
            let drives = Folders {
                media: media.clone(),
            };
            let shared = collection();
            let mut store = Counted {
                dir: StateDir::open(&state).unwrap(),
                flushes: &flushes,
                at_index: Vec::new(),
                at_plan: 0,
            };
            look(&shared, &drives, &mut store, &|_| ());
            let mut fs = CollectionDir::open(&inside).unwrap();
            let art = ArtStore::new(&state.join("art"), &state.join("art"));
            let ids = [GAME.to_owned()];
            let before = flushes();
            let deleted = delete(&shared, &mut fs, &drives, &mut store, &art, &ids);
            assert_eq!(deleted, Ok(ids.to_vec()));
            (before, store.at_index, store.at_plan)
        });
        unmount(&stick);
        let (before, at_index, at_plan) = counts.unwrap();
        assert_eq!(at_index.len(), 1);
        assert!(before < at_index[0], "{make}: the rename");
        assert!(at_index[0] < at_plan, "{make}: the removal");
    }
}

/// What a move of `count` games with files of `sizes` asks for at `home`, and what they then take there. They are removed
/// again.
fn need_and_use(home: &Path, count: usize, sizes: &[u64]) -> (u64, u64) {
    // A set of more than one file begins with its cue sheet.
    let name = |n: usize| match (n, sizes.len()) {
        (0, 1) => "a.nes".to_owned(),
        (0, _) => "a.cue".to_owned(),
        (n, _) => format!("a (track {n:03}).bin"),
    };
    let files: Vec<String> = (0..sizes.len()).map(name).collect();
    let sha1 = "0".repeat(40);
    let member = |(name, size): (&String, &u64)| {
        format!(r#"{{"name": "{name}", "size": {size}, "sha1": "{sha1}"}}"#)
    };
    let members: Vec<String> = files.iter().zip(sizes).map(member).collect();
    let id = |n: usize| format!("{n:032x}");
    let primary = usize::from(sizes.len() > 1);
    let entry = |n: usize| {
        let (id, members) = (id(n), members.join(","));
        format!(
            r#"{{"id": "{id}", "system": "nes", "title": "A", "added": 1, "discs": 1, "primary": {primary}, "members": [{members}]}}"#
        )
    };
    let entries: Vec<String> = (0..count).map(entry).collect();
    let index = format!(r#"{{"version": 1, "entries": [{}]}}"#, entries.join(","));
    let (index, left_out) = Index::parse(&index, &systems()).unwrap();
    assert!(left_out.is_empty(), "{left_out:?}");

    let drive = Dir::open(home).unwrap();
    let before = drive.space().unwrap();
    let disk = Disk {
        block: before.block,
        largest_file: u64::from(u32::MAX),
    };
    for n in 0..count {
        let set = home.join("nes").join(id(n));
        std::fs::create_dir_all(&set).unwrap();
        for (name, size) in files.iter().zip(sizes) {
            std::fs::write(set.join(name), vec![1; *size as usize]).unwrap();
        }
    }
    assert!(Command::new("sync").status().unwrap().success());
    let used = before.free - drive.space().unwrap().free;
    std::fs::remove_dir_all(home.join("nes")).unwrap();
    assert!(Command::new("sync").status().unwrap().success());
    (need(index.all(), Some(disk)), used)
}

/// RUY-2307: `room::need` is never less than what the games take on a real drive, and not much more, for the file
/// systems and clusters locations are on and for the console's own, whose block is [`CONSOLE`]'s: many small games on the largest clusters, a set of many files, one
/// game. What the file system says is the cluster it was made with. As above only for root, and where the
/// program that makes it is.
#[test]
fn the_room_a_move_asks_for_is_what_a_drive_uses() {
    let formats: [(&str, &[&str], u64); 7] = [
        ("mkfs.xfs", &["-q"], CONSOLE.block),
        ("mkfs.exfat", &["-c", "128K"], 128 << 10),
        ("mkfs.exfat", &["-c", "4K"], 4 << 10),
        ("mkfs.vfat", &["-F", "32", "-s", "128"], 64 << 10),
        ("mkfs.vfat", &["-F", "32", "-s", "8"], 4 << 10),
        ("mkfs.ntfs", &["-F", "-Q", "-c", "4096"], 4 << 10),
        ("mkfs.ntfs", &["-F", "-Q", "-c", "65536"], 64 << 10),
    ];
    let hundred = [5000; 100];
    let games: [(usize, &[u64]); 4] = [
        (600, &[40_000]),
        (20, &hundred),
        (1, &[1]),
        (40, &[1, 70_000]),
    ];
    for (make, options, cluster) in formats {
        let what = format!("{make} {options:?}");
        let tmp = tempfile::tempdir().unwrap();
        let (image, at) = (tmp.path().join("image"), tmp.path().join("at"));
        std::fs::create_dir(&at).unwrap();
        // Holes: only what is written takes room here.
        let file = std::fs::File::create(&image).unwrap();
        file.set_len(5 << 30).unwrap();
        let (image, at) = (image.to_str().unwrap(), at.to_str().unwrap());
        let made = run(make, &[options, &[image]].concat());
        if made.is_none() {
            eprintln!("{what}: not made here: not run");
            continue;
        }
        for (count, sizes) in games {
            // Mounted for each: XFS gives the room of what was removed back later, at the latest when it is unmounted.
            if run("mount", &["-o", "loop", image, at]).is_none() {
                eprintln!("{what}: not mounted here: not run");
                break;
            }
            let measured = std::panic::catch_unwind(|| {
                let home = Path::new(at).join(HOME);
                std::fs::create_dir_all(&home).unwrap();
                let block = Dir::open(&home).unwrap().space().unwrap().block;
                (block, need_and_use(&home, count, sizes))
            });
            unmount(Path::new(at));
            let (block, (need, used)) = measured.unwrap();
            assert_eq!(block, cluster, "{what}");
            eprintln!("{what}: {count} games: need {need}, used {used}");
            assert!(need >= used, "{what}: {count} games: {need} for {used}");
            // NTFS has a short folder and a very short file in its table of files and gives them no cluster; XFS
            // has a short folder in its inode.
            let short = if matches!(make, "mkfs.ntfs" | "mkfs.xfs") {
                2 * count as u64
            } else {
                0
            };
            let most = used + used * 3 / 10 + (24 + short) * block;
            assert!(need <= most, "{what}: {count} games: {need} for {used}");
        }
    }
}

/// The bytes this thread has had read from a disk.
fn read_from_disk() -> u64 {
    let io = std::fs::read_to_string("/proc/thread-self/io").unwrap();
    let read = io.lines().find_map(|l| l.strip_prefix("read_bytes: "));
    read.unwrap().parse().unwrap()
}

/// Whether a drive still answers is asked of its device: the marker, which the kernel has in memory, is read
/// from the disk again. Where the build's folder is on no disk (tmpfs) that cannot be seen.
#[test]
fn an_answer_of_a_drive_comes_from_its_disk() {
    let tmp = tempfile::tempdir_in(env!("CARGO_TARGET_TMPDIR")).unwrap();
    fill(&tmp.path().join("STICK"));
    let marker = std::fs::File::open(tmp.path().join("STICK").join(HOME).join(MARKER)).unwrap();
    marker.sync_all().unwrap();
    let drives = Folders {
        media: tmp.path().to_path_buf(),
    };
    let drive = drives.open("STICK").unwrap();
    let before = read_from_disk();
    ruya_fs::drop_cached(&marker).unwrap();
    std::io::read_to_string(&marker).unwrap();
    if read_from_disk() == before {
        eprintln!("the build's folder is on no disk: not run");
        return;
    }
    let before = read_from_disk();
    std::fs::read(tmp.path().join("STICK").join(HOME).join(MARKER)).unwrap();
    assert_eq!(read_from_disk(), before, "it is in memory");
    drives.answers(&drive).unwrap();
    assert!(read_from_disk() > before, "and read again");
}

/// The folder `folder` of the drive OTHER, mounted over that of STICK.
fn bind(media: &Path, folder: &str) {
    let mounted = Command::new("mount")
        .arg("--bind")
        .args(["OTHER", "STICK"].map(|drive| media.join(drive).join(folder)))
        .status();
    assert!(mounted.unwrap().success());
}

#[test]
fn a_home_on_another_mount_is_refused() {
    if let Ok(folder) = std::env::var(MOUNTED) {
        return refused_with(&folder);
    }
    let own = |program: &Path| {
        let mut command = Command::new("unshare");
        command.args(["--user", "--map-root-user", "--mount"]);
        command.arg(program);
        command
    };
    let namespaces = own(Path::new("true")).output();
    if !ruya_fs::unique_mount_ids() || !namespaces.is_ok_and(|o| o.status.success()) {
        let why = "no unique mount ids or no mount namespace here";
        assert!(std::env::var_os(REQUIRED).is_none(), "{why}");
        eprintln!("{why}: not run");
        return;
    }
    for folder in ["RuyaOS", HOME] {
        let mut child = own(&std::env::current_exe().unwrap());
        child.args(["--exact", "a_home_on_another_mount_is_refused"]);
        let out = child.env(MOUNTED, folder).output().unwrap();
        let said = String::from_utf8_lossy(&out.stdout);
        assert!(out.status.success(), "{folder}: {said}");
        assert!(said.contains("1 passed"), "{folder}: {said}");
    }
}
