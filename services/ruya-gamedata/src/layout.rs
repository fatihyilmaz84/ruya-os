//! The layout of the collection (ADR-048 A8): `<system>/<entry-id>/<member>` below the collection
//! root (`/var/lib/ruyaos/roms`), each member under its original file name; folders 0700 and files
//! 0644, all owned by ruya-gamedata (A4: the folders are the access control, the file mode lets a
//! path-only emulator reopen `/proc/self/fd/N` read-only). A drive's copy (`RuyaOS/ROMs/`, later)
//! has the same layout. This module is the one place that turns ids and names into a path: every
//! part is checked first, so nothing a caller or the index says reaches the file system as `..`, a
//! slash or a hidden name.

use std::io;
use std::path::{Path, PathBuf};

use crate::status::Status;
use crate::systems::Systems;

/// The internal collection (the unit's StateDirectory).
pub const COLLECTION_DIR: &str = "/var/lib/ruyaos/roms";
/// The mode of the collection's folders.
pub const DIR_MODE: u32 = 0o700;
/// The mode of its files.
pub const FILE_MODE: u32 = 0o644;
/// The longest member file name, in bytes (a file name on Linux).
pub const MAX_MEMBER_NAME: usize = 255;

/// A member file name as the collection keeps it: not empty, at most `MAX_MEMBER_NAME` bytes, no
/// `/`, no NUL or other control character, and not starting with `.` (so never `.` or `..`, and no
/// hidden file).
pub fn valid_member_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= MAX_MEMBER_NAME
        && !name.starts_with('.')
        && !name.contains('/')
        && !name.chars().any(char::is_control)
}

/// The folder of an entry below the collection root: `<system>/<entry>`. A system that is not in
/// `systems`, or an entry id that is not `ruya_ids::valid_entry_id`, is `InvalidArgument`.
pub fn entry_dir(systems: &Systems, system: &str, entry: &str) -> Result<PathBuf, Status> {
    if !systems.contains(system) || !ruya_ids::valid_entry_id(entry) {
        return Err(Status::InvalidArgument);
    }
    Ok(Path::new(system).join(entry))
}

/// The path of a member below the collection root: `<system>/<entry>/<member>`; `InvalidArgument`
/// for anything `entry_dir` or `valid_member_name` refuses.
pub fn member_path(
    systems: &Systems,
    system: &str,
    entry: &str,
    member: &str,
) -> Result<PathBuf, Status> {
    let dir = entry_dir(systems, system, entry)?;
    if !valid_member_name(member) {
        return Err(Status::InvalidArgument);
    }
    Ok(dir.join(member))
}

/// The writes of the collection, relative to its root (`RootFs` on the real folder, a fake in
/// tests). Only the mover writes (ADR-048 A10 point 1: through the StateDirectory path, never the
/// read-only view the fds come from).
pub trait CollectionFs {
    /// Make the folders of `rel` that are missing, each with `mode`.
    fn make_dirs(&mut self, rel: &Path, mode: u32) -> io::Result<()>;
    /// Write the file `rel` (its folder exists) with `bytes`, then give it `mode`.
    fn write_file(&mut self, rel: &Path, bytes: &[u8], mode: u32) -> io::Result<()>;
}

/// Put one member into the collection: the entry's folders 0700, the file 0644. A bad system,
/// entry id or member name is `InvalidArgument` before anything is written; a write that fails is
/// `Failed` (logged).
pub fn place(
    fs: &mut dyn CollectionFs,
    systems: &Systems,
    system: &str,
    entry: &str,
    member: &str,
    bytes: &[u8],
) -> Result<(), Status> {
    let path = member_path(systems, system, entry, member)?;
    let dir = entry_dir(systems, system, entry)?;
    fs.make_dirs(&dir, DIR_MODE)
        .and_then(|()| fs.write_file(&path, bytes, FILE_MODE))
        .map_err(|e| {
            eprintln!("ruya-gamedata: cannot write {}: {e}", path.display());
            Status::Failed
        })
}

/// `CollectionFs` on a real folder, through `ruya-fs` (every folder below it opened without
/// following a link; a new folder is 0700, a file is written atomically and then set to its mode).
pub struct RootFs {
    root: ruya_fs::Dir,
}

impl RootFs {
    pub fn open(root: &Path) -> io::Result<RootFs> {
        Ok(RootFs {
            root: ruya_fs::Dir::open(root)?,
        })
    }
}

impl CollectionFs for RootFs {
    fn make_dirs(&mut self, rel: &Path, mode: u32) -> io::Result<()> {
        // ruya-fs makes every folder 0700 (`ruya_fs::PRIVATE_DIR`), the collection's mode.
        if mode != ruya_fs::PRIVATE_DIR {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!("folders are {:o}, not {mode:o}", ruya_fs::PRIVATE_DIR),
            ));
        }
        self.root.make_dirs(rel).map(drop)
    }

    fn write_file(&mut self, rel: &Path, bytes: &[u8], mode: u32) -> io::Result<()> {
        self.root.write(rel, bytes)?;
        self.root.set_mode(rel, mode)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    const ENTRY: &str = "0123456789abcdef0123456789abcdef";

    fn systems() -> Systems {
        Systems::parse("[[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\n").unwrap()
    }

    /// What was made: path -> (mode, bytes; None for a folder).
    #[derive(Default)]
    struct FakeFs {
        made: BTreeMap<PathBuf, (u32, Option<Vec<u8>>)>,
        fail: bool,
    }

    impl CollectionFs for FakeFs {
        fn make_dirs(&mut self, rel: &Path, mode: u32) -> io::Result<()> {
            let mut at = PathBuf::new();
            for part in rel.components() {
                at.push(part);
                self.made.entry(at.clone()).or_insert((mode, None));
            }
            Ok(())
        }
        fn write_file(&mut self, rel: &Path, bytes: &[u8], mode: u32) -> io::Result<()> {
            if self.fail {
                return Err(io::Error::other("disk full"));
            }
            assert!(
                self.made.contains_key(rel.parent().unwrap()),
                "no folder for {rel:?}"
            );
            self.made
                .insert(rel.to_path_buf(), (mode, Some(bytes.to_vec())));
            Ok(())
        }
    }

    #[test]
    fn a_member_goes_to_system_entry_member_with_its_modes() {
        let mut fs = FakeFs::default();
        place(&mut fs, &systems(), "nes", ENTRY, "Game (USA).nes", b"rom").unwrap();
        let entry = Path::new("nes").join(ENTRY);
        let file = entry.join("Game (USA).nes");
        let want: BTreeMap<PathBuf, (u32, Option<Vec<u8>>)> = [
            (PathBuf::from("nes"), (0o700, None)),
            (entry, (0o700, None)),
            (file, (0o644, Some(b"rom".to_vec()))),
        ]
        .into_iter()
        .collect();
        assert_eq!(fs.made, want);
    }

    #[test]
    fn bad_names_are_a_status_and_write_nothing() {
        for bad in [
            "a/b",
            "..",
            ".",
            ".hidden",
            "a\0b",
            "a\nb",
            "",
            &"x".repeat(256),
        ] {
            let mut fs = FakeFs::default();
            assert_eq!(
                place(&mut fs, &systems(), "nes", ENTRY, bad, b"x"),
                Err(Status::InvalidArgument),
                "{bad:?}"
            );
            assert!(fs.made.is_empty(), "{bad:?}");
        }
        // The longest name is taken; a name with spaces, brackets and non-ASCII letters too.
        for good in [
            &"x".repeat(255),
            "Pok\u{e9}mon - Red (USA, Europe) [!].gb",
            "a..b",
            "a\\b",
        ] {
            assert!(valid_member_name(good), "{good:?}");
        }
    }

    #[test]
    fn an_unknown_system_or_a_bad_entry_is_a_status() {
        let mut fs = FakeFs::default();
        for (system, entry) in [
            ("snes", ENTRY),
            ("../x", ENTRY),
            ("nes", "abc"),
            ("nes", "../../etc/passwd/../../../ab"),
        ] {
            assert_eq!(
                place(&mut fs, &systems(), system, entry, "a.nes", b"x"),
                Err(Status::InvalidArgument),
                "{system} {entry}"
            );
        }
        assert!(fs.made.is_empty());
    }

    #[test]
    fn a_failed_write_is_failed() {
        let mut fs = FakeFs {
            fail: true,
            ..FakeFs::default()
        };
        assert_eq!(
            place(&mut fs, &systems(), "nes", ENTRY, "a.nes", b"x"),
            Err(Status::Failed)
        );
    }

    #[test]
    fn the_real_folder_gets_the_layout() {
        let dir = tempfile::tempdir().unwrap();
        let mut fs = RootFs::open(dir.path()).unwrap();
        place(&mut fs, &systems(), "nes", ENTRY, "a.nes", b"rom").unwrap();
        let file = dir.path().join("nes").join(ENTRY).join("a.nes");
        assert_eq!(std::fs::read(&file).unwrap(), b"rom");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = |p: &Path| std::fs::metadata(p).unwrap().permissions().mode() & 0o7777;
            assert_eq!(mode(&dir.path().join("nes")), 0o700);
            assert_eq!(mode(&dir.path().join("nes").join(ENTRY)), 0o700);
            assert_eq!(mode(&file), 0o644);
        }
    }
}
