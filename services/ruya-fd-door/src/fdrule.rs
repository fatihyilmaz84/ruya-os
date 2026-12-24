//! The one rule that decides whether an fd may leave the service (ADR-048 A10 point 2). It is
//! applied to what `fstat` says about the opened fd itself, never to a look at the path before the
//! open (which a swap between the look and the open would defeat): the fd is a regular file, is not
//! group- or other-writable, and its owner is no uid an app can run as
//! (`ruya_accounts::account::may_be_profile_uid`: a profile's or a guest's). The fd carries the
//! mount it was opened through, so on a writable mount (a drive mounted after the service
//! started, A10 point 2) a 0666 or profile-owned file could be reopened for writing through
//! `/proc/self/fd/N`: this rule is the guard there. `open.rs` opens the fds and calls it; nothing
//! else decides.

use std::fmt;

/// What kind of file an fd is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FileKind {
    Regular,
    Directory,
    Symlink,
    Fifo,
    Other,
}

/// What `fstat` of an fd says, as far as the rule needs it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FileStat {
    pub kind: FileKind,
    /// The permission bits (`st_mode & 0o7777`).
    pub mode: u32,
    pub uid: u32,
}

/// Why an fd may not leave.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// Not a regular file.
    NotRegular(FileKind),
    /// Group- or other-writable: anyone holding the fd could reopen it for writing.
    Writable(u32),
    /// Owned by a uid an app can run as: that app could reopen it for writing or change its mode.
    AppOwned(u32),
}

impl fmt::Display for Refusal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Refusal::NotRegular(kind) => write!(f, "not a regular file ({kind:?})"),
            Refusal::Writable(mode) => write!(f, "group- or other-writable (mode {mode:04o})"),
            Refusal::AppOwned(uid) => write!(f, "owned by uid {uid}, a uid an app can run as"),
        }
    }
}

/// The bits that make a file writable for someone other than its owner.
const SHARED_WRITE: u32 = 0o022;

/// May an fd with this `fstat` leave the service? (The one rule.)
pub fn may_leave(stat: &FileStat) -> Result<(), Refusal> {
    if stat.kind != FileKind::Regular {
        return Err(Refusal::NotRegular(stat.kind));
    }
    if stat.mode & SHARED_WRITE != 0 {
        return Err(Refusal::Writable(stat.mode));
    }
    if ruya_accounts::account::may_be_profile_uid(stat.uid) {
        return Err(Refusal::AppOwned(stat.uid));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// ruya-gamedata's own uid as sysusers gives it (a system uid).
    const GAMEDATA: u32 = 980;
    /// ruya-shell's, who owns every file of a FAT, exFAT or NTFS drive (ADR-048 A42.3).
    const SHELL: u32 = 972;

    fn file(mode: u32, uid: u32) -> FileStat {
        FileStat {
            kind: FileKind::Regular,
            mode,
            uid,
        }
    }

    #[test]
    fn the_collections_own_files_and_a_drives_leave() {
        for (mode, uid) in [
            (0o644, GAMEDATA),
            (0o444, GAMEDATA),
            (0o600, GAMEDATA),
            (0o644, 0),
            (0o644, SHELL),
            (0o755, 65534),
        ] {
            assert_eq!(may_leave(&file(mode, uid)), Ok(()), "{mode:o} {uid}");
        }
    }

    #[test]
    fn only_a_regular_file_leaves() {
        for kind in [
            FileKind::Directory,
            FileKind::Symlink,
            FileKind::Fifo,
            FileKind::Other,
        ] {
            let st = FileStat {
                kind,
                mode: 0o644,
                uid: GAMEDATA,
            };
            assert_eq!(may_leave(&st), Err(Refusal::NotRegular(kind)), "{kind:?}");
        }
    }

    #[test]
    fn a_group_or_other_writable_file_stays() {
        for mode in [0o666, 0o664, 0o646, 0o620, 0o602, 0o777] {
            assert_eq!(
                may_leave(&file(mode, GAMEDATA)),
                Err(Refusal::Writable(mode)),
                "{mode:o}"
            );
        }
    }

    #[test]
    fn a_file_a_profile_or_a_guest_owns_stays() {
        for uid in [1000, 1001, 49999, 50000, 59999] {
            assert_eq!(
                may_leave(&file(0o644, uid)),
                Err(Refusal::AppOwned(uid)),
                "{uid}"
            );
        }
    }

    #[test]
    fn the_refusals_say_why() {
        assert_eq!(
            Refusal::Writable(0o666).to_string(),
            "group- or other-writable (mode 0666)"
        );
        assert!(Refusal::AppOwned(1001).to_string().contains("uid 1001"));
        assert!(Refusal::NotRegular(FileKind::Fifo)
            .to_string()
            .contains("Fifo"));
    }
}
