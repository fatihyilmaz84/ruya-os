//! The layout of the collection (ADR-048 A8): `<system>/<entry-id>/<member>` below the collection
//! root (`/var/lib/ruyaos/roms`), each member under its original file name; folders 0700 and files
//! 0644, all owned by ruya-gamedata (A4: the folders are the access control, the file mode lets a
//! path-only emulator reopen `/proc/self/fd/N` read-only). An entry that needs a system (A11
//! point 6, `index.rs`) is in `needs-system/<entry-id>/` ([`NEEDS_SYSTEM_DIR`]: a hyphen is outside
//! the system-id grammar, so no system folder can be it). While the mover fills a set it is the
//! hidden folder `<system>/.<entry-id>/` ([`temp_set_name`]): no entry id and no member name starts
//! with a dot, so it can collide with nothing. SetSystem (ADR-048 A36) renames
//! `<old>/<entry-id>` to `<new>/<entry-id>` whole (`fsio::SetFolders::move_set`); a Delete removes it
//! (never through a link). A location on a drive (`RuyaOS/ROMs/`, ADR-048 A42) has the same layout; there
//! the hidden folder is also where a Delete puts a set aside (`drive_sets.rs`), and modes and owners are
//! the mount's. This module is the one place that turns ids and names into a path: every part is
//! checked first, so nothing a caller or the index says reaches the file system as `..`, a slash
//! or a hidden name.

use std::path::{Path, PathBuf};

use crate::status::Status;
use ruya_systems::Systems;

/// The internal collection (the unit's StateDirectory).
pub const COLLECTION_DIR: &str = "/var/lib/ruyaos/roms";
/// The mode of the collection's folders.
pub const DIR_MODE: u32 = 0o700;
/// The mode of its files.
pub const FILE_MODE: u32 = 0o644;
/// The folder of the entries that need a system (A11 point 6; their index `system` is `""`); the import
/// helper's `check` names it too.
pub use ruya_ids::NEEDS_SYSTEM_DIR;

/// The folder below the collection root that holds the entries of `system` (`""`: those that
/// need one). A system that is not in `systems` is `InvalidArgument`.
pub fn system_dir<'a>(systems: &Systems, system: &'a str) -> Result<&'a str, Status> {
    if system.is_empty() || systems.contains(system) {
        Ok(folder_of(system))
    } else {
        Err(Status::InvalidArgument)
    }
}

/// The folder of a system the index already checked (an index entry's `system`): `""` is
/// [`NEEDS_SYSTEM_DIR`], any other the system id itself. A caller with a system it has not checked
/// uses [`system_dir`].
pub fn folder_of(system: &str) -> &str {
    if system.is_empty() {
        NEEDS_SYSTEM_DIR
    } else {
        system
    }
}

/// The folder of an entry below the collection root: `<system>/<entry>`. A system `system_dir`
/// refuses, or an entry id that is not `ruya_ids::valid_entry_id`, is `InvalidArgument`.
pub fn entry_dir(systems: &Systems, system: &str, entry: &str) -> Result<PathBuf, Status> {
    let dir = system_dir(systems, system)?;
    if !ruya_ids::valid_entry_id(entry) {
        return Err(Status::InvalidArgument);
    }
    Ok(Path::new(dir).join(entry))
}

/// The name of the hidden folder a set is filled in, next to where it will be: `.<entry>`.
pub fn temp_set_name(entry: &str) -> String {
    format!(".{entry}")
}

/// The path of a member below the collection root: `<system>/<entry>/<member>`; `InvalidArgument`
/// for anything `entry_dir` refuses and for a member name that is not `ruya_fs::valid_file_name`
/// (the one file-name rule: no `/` or `\`, no control character, nothing hidden, at most 255
/// bytes).
pub fn member_path(
    systems: &Systems,
    system: &str,
    entry: &str,
    member: &str,
) -> Result<PathBuf, Status> {
    let dir = entry_dir(systems, system, entry)?;
    if !ruya_fs::valid_file_name(member) {
        return Err(Status::InvalidArgument);
    }
    Ok(dir.join(member))
}

#[cfg(test)]
mod tests {
    use super::*;

    const ENTRY: &str = "0123456789abcdef0123456789abcdef";

    fn systems() -> Systems {
        Systems::parse("[[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\n").unwrap()
    }

    #[test]
    fn a_member_goes_to_system_entry_member() {
        assert_eq!(
            member_path(&systems(), "nes", ENTRY, "Game (USA).nes"),
            Ok(Path::new("nes").join(ENTRY).join("Game (USA).nes"))
        );
        // An entry that needs a system: its own folder, which no system id can name.
        assert_eq!(
            member_path(&systems(), "", ENTRY, "Disc.cue"),
            Ok(Path::new(NEEDS_SYSTEM_DIR).join(ENTRY).join("Disc.cue"))
        );
        assert!(!ruya_ids::valid_system_id(NEEDS_SYSTEM_DIR));
        assert_eq!(temp_set_name(ENTRY), format!(".{ENTRY}"));
        assert!(!ruya_fs::valid_file_name(&temp_set_name(ENTRY)));
        assert!(!ruya_ids::valid_entry_id(&temp_set_name(ENTRY)));
    }

    #[test]
    fn bad_names_are_a_status_and_write_nothing() {
        for bad in [
            "a/b",
            "a\\b",
            "..",
            ".",
            ".hidden",
            "a\0b",
            "a\nb",
            "",
            &"x".repeat(256),
        ] {
            assert_eq!(
                member_path(&systems(), "nes", ENTRY, bad),
                Err(Status::InvalidArgument),
                "{bad:?}"
            );
        }
        // The longest name is placed; a name with spaces, brackets and non-ASCII letters too.
        for good in [
            &"x".repeat(255),
            "Pok\u{e9}mon - Red (USA, Europe) [!].gb",
            "a..b",
        ] {
            assert!(
                member_path(&systems(), "nes", ENTRY, good).is_ok(),
                "{good:?}"
            );
        }
    }

    #[test]
    fn an_unknown_system_or_a_bad_entry_is_a_status() {
        for (system, entry) in [
            ("snes", ENTRY),
            ("../x", ENTRY),
            (NEEDS_SYSTEM_DIR, ENTRY),
            ("nes", "abc"),
            ("nes", "../../etc/passwd/../../../ab"),
        ] {
            assert_eq!(
                member_path(&systems(), system, entry, "a.nes"),
                Err(Status::InvalidArgument),
                "{system} {entry}"
            );
        }
    }
}
