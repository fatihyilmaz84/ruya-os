//! Every refusal of an import has a name (ADR-048 A11 point 5): a [`Problem`] is about one file,
//! folder, archive or set and the job goes on; a [`Failure`] ends the job; a [`Refusal`] answers a
//! connection that is not a request of `ruya-gamedata`. The names are what the job record shows
//! (RUY-1310) and what `vm-roms-check.sh import` looks for; the numbers are the wire's.

macro_rules! codes {
    ($(#[$meta:meta])* $name:ident { $($(#[$vmeta:meta])* $variant:ident = $code:literal, $text:literal;)+ }) => {
        $(#[$meta])*
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
        pub enum $name {
            $($(#[$vmeta])* $variant = $code,)+
        }

        impl $name {
            /// Every value, in code order.
            pub const ALL: &'static [$name] = &[$($name::$variant),+];

            /// The number on the wire.
            pub fn code(self) -> u8 {
                self as u8
            }

            pub fn from_code(code: u8) -> Option<$name> {
                $name::ALL.iter().copied().find(|v| v.code() == code)
            }

            /// The name in the job record and the journal.
            pub fn as_str(self) -> &'static str {
                match self {
                    $($name::$variant => $text,)+
                }
            }
        }

        impl std::fmt::Display for $name {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str(self.as_str())
            }
        }
    };
}

codes! {
    /// Why one file, folder, archive or set was not imported (the job goes on).
    Problem {
        /// A folder or a file could not be read (the kernel's error is never sent or logged:
        /// it names paths of the drive and of this process).
        Unreadable = 1, "unreadable";
        /// The walk stopped short for a reason it does not name (a name that is not UTF-8, a
        /// listing cut by the clock).
        WalkIncomplete = 2, "walk-incomplete";
        /// More than `MAX_WALKED` entries on the drive: the rest was not looked at.
        TooManyFiles = 3, "too-many-files";
        /// A folder deeper than `MAX_DEPTH` levels: what is below it was not looked at.
        TooDeep = 4, "too-deep";
        /// A name over `MAX_NAME` bytes or a path over `MAX_PATH` bytes.
        PathTooLong = 5, "path-too-long";
        /// A name with a control character, a direction override, a backslash or nothing in it.
        BadName = 6, "bad-name";
        /// An archive entry whose path is absolute, holds `..` or `.`, an empty part or a drive
        /// letter.
        UnsafePath = 7, "unsafe-path";
        /// A symbolic link, a device, a FIFO or a socket (on the drive or in an archive): never
        /// followed, opened or made.
        LinkOrDevice = 8, "link-or-device";
        /// An archive with more than `MAX_ARCHIVE_ENTRIES` entries: nothing of it is imported.
        TooManyEntries = 9, "archive-too-many-entries";
        /// A file (loose on the drive or a member of an archive) of more than
        /// `MAX_MEMBER_BYTES`, counted as it is written.
        MemberTooLarge = 10, "member-too-large";
        /// An archive that unpacked past `MAX_ARCHIVE_BYTES`: nothing of it is imported.
        ArchiveTooLarge = 11, "archive-too-large";
        /// A member that wrote more than `MAX_RATIO` bytes per byte read (in a solid 7z block,
        /// the block's bytes): nothing of that block is imported.
        RatioBomb = 12, "ratio-bomb";
        /// An archive inside an archive: not unpacked (depth 1).
        NestedArchive = 13, "nested-archive";
        /// A 7z dictionary over `MAX_DICTIONARY`: nothing of the archive is imported.
        DictionaryTooLarge = 14, "dictionary-too-large";
        /// An archive (or a member's data) that is damaged or not what its name says.
        BadArchive = 15, "bad-archive";
        /// An encrypted entry or a compression method the helper does not read.
        UnsupportedArchive = 16, "unsupported-archive";
        /// A cue, gdi or m3u that is too big, not UTF-8 or not its format.
        SetBad = 17, "set-bad";
        /// A cue, gdi or m3u that names no member. Since ADR-048 A20 point 5 the helper counts it
        /// as not a game (`not_games`) and never sends it; the code stays, as every code does.
        SetEmpty = 18, "set-empty";
        /// A member a set names is not in its folder.
        MemberMissing = 19, "member-missing";
        /// A member named with a folder, `..`, `/`, `\`, a drive letter or a hidden name: a set
        /// names its folder's own files only.
        MemberNotSibling = 20, "member-not-sibling";
        /// A member that is a symbolic link.
        MemberLink = 21, "member-link";
        /// A member that is a folder, a device or anything but a regular file.
        MemberNotFile = 22, "member-not-file";
        /// A set that names the same member twice.
        MemberDuplicate = 23, "member-duplicate";
        /// A member another set of the folder already has.
        MemberShared = 24, "member-shared";
        /// A member name that matches two files of the folder when case is ignored, and neither
        /// exactly.
        MemberAmbiguous = 25, "member-ambiguous";
        /// An m3u that names itself or another m3u (no nesting).
        SetNested = 26, "set-nested";
        /// A set of more than `MAX_MEMBERS` members (ADR-048 A10 point 3).
        TooManyMembers = 27, "too-many-members";
        // 28 was `duplicate`: ruya-gamedata's mover alone decides that (ADR-048 A30).
        /// A cue, gdi or m3u read past `MAX_DESCRIPTOR_TEXT`, the bytes of descriptors the job
        /// holds at once (one folder's, and those of an archive in it): it is not read, and the
        /// files it names are the folder's loose files.
        TooManySets = 29, "too-many-sets";
        /// A set's folder on a location (a check, ADR-048 A42.11) that holds no game, more than one, or a
        /// folder: nothing of it is filed.
        NotOneGame = 30, "not-one-game";
    }
}

impl Problem {
    /// The stable word a player-facing list shows for this problem (ADR-048 A16 point 12;
    /// GameData1's ScanProblem `reason`): one of [`REASONS`], several codes each. [`Problem::as_str`]
    /// stays the exact name for a Details line. `too-many-files` and `too-deep` name a folder,
    /// every other reason a file (or an entry of an archive).
    pub fn reason(self) -> &'static str {
        match self {
            Problem::Unreadable | Problem::WalkIncomplete => "unreadable",
            Problem::BadArchive | Problem::SetBad => "damaged",
            Problem::UnsupportedArchive | Problem::NestedArchive => "unsupported",
            Problem::TooManyEntries
            | Problem::MemberTooLarge
            | Problem::ArchiveTooLarge
            | Problem::RatioBomb
            | Problem::DictionaryTooLarge => "too-large",
            Problem::PathTooLong | Problem::BadName | Problem::UnsafePath => "bad-name",
            Problem::LinkOrDevice | Problem::MemberLink | Problem::MemberNotFile => "not-a-file",
            Problem::SetEmpty
            | Problem::MemberMissing
            | Problem::MemberNotSibling
            | Problem::MemberDuplicate
            | Problem::MemberShared
            | Problem::MemberAmbiguous
            | Problem::SetNested
            | Problem::TooManyMembers
            | Problem::TooManySets
            | Problem::NotOneGame => "bad-set",
            Problem::TooManyFiles | Problem::TooDeep => "too-many-files",
        }
    }
}

/// Every reason a problem of an import has, in GameData1.xml's order: the one word list (ADR-048
/// A21.7 point 5). [`Problem::reason`] gives all but the last three, which only `ruya-gamedata`'s
/// mover gives (`mover::Problem::reason`), so a scan never does; the two together give every word.
pub const REASONS: &[&str] = &[
    "unreadable",
    "damaged",
    "unsupported",
    "too-large",
    "bad-name",
    "not-a-file",
    "bad-set",
    "too-many-files",
    "duplicate",
    "no-space",
    "failed",
];

codes! {
    /// Why the job ended before it was done (the last message of the connection).
    Failure {
        /// The staging folder could not be written (the kernel's error is in the journal only
        /// as its kind).
        StageFailed = 1, "stage-failed";
        /// The staging file system would keep less than `RESERVE_BYTES` free.
        NoSpace = 2, "no-space";
        /// The drive's root could not be read at all.
        DriveUnreadable = 3, "drive-unreadable";
    }
}

codes! {
    /// Why a connection got no import at all.
    Refusal {
        /// Not one request of the wire's grammar with exactly its folder descriptors (two for an
        /// import, one for a scan or a check), or an import or a check that names a system
        /// systems.toml does not.
        BadRequest = 1, "bad-request";
        /// The peer (`SO_PEERCRED`) is not the `ruya-gamedata` user (root is refused too), or
        /// that user does not exist: nothing was received.
        NotThePeer = 2, "not-the-peer";
        /// The helper could not read `/usr/share/ruyaos/systems.toml` (through `ruya-systems`),
        /// which decides what is a game (ADR-048 A16 point 3): nothing of the drive was read.
        NoSystems = 3, "no-systems";
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    fn distinct<T: Copy + std::fmt::Debug>(
        all: &[T],
        code: fn(T) -> u8,
        name: fn(T) -> &'static str,
    ) {
        let codes: HashSet<u8> = all.iter().map(|v| code(*v)).collect();
        let names: HashSet<&str> = all.iter().map(|v| name(*v)).collect();
        assert_eq!(codes.len(), all.len(), "codes repeat: {all:?}");
        assert_eq!(names.len(), all.len(), "names repeat: {all:?}");
        assert!(!codes.contains(&0), "0 is no code");
    }

    #[test]
    fn every_code_and_name_is_one_value() {
        distinct(Problem::ALL, Problem::code, Problem::as_str);
        distinct(Failure::ALL, Failure::code, Failure::as_str);
        distinct(Refusal::ALL, Refusal::code, Refusal::as_str);
        for p in Problem::ALL {
            assert_eq!(Problem::from_code(p.code()), Some(*p));
            assert!(p
                .as_str()
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b == b'-'));
        }
        assert_eq!(Problem::from_code(0), None);
        assert_eq!(Problem::from_code(200), None);
    }

    /// RUY-1885 (ADR-048 A16 point 12): every code has a reason of the one list (A21.7 point 5: a
    /// subset of it; the mover's test, `ruya-gamedata`, checks that the two give every word), and
    /// the groups are the ones GameData1.xml names.
    #[test]
    fn every_problem_has_a_reason() {
        let used: HashSet<&str> = Problem::ALL.iter().map(|p| p.reason()).collect();
        let listed: HashSet<&str> = REASONS.iter().copied().collect();
        assert_eq!(listed.len(), REASONS.len(), "a reason is listed twice");
        assert!(used.is_subset(&listed), "{used:?}");
        let of = |reason: &str| -> Vec<&str> {
            Problem::ALL
                .iter()
                .filter(|p| p.reason() == reason)
                .map(|p| p.as_str())
                .collect()
        };
        assert_eq!(of("unreadable"), ["unreadable", "walk-incomplete"]);
        assert_eq!(of("damaged"), ["bad-archive", "set-bad"]);
        assert_eq!(of("unsupported"), ["nested-archive", "unsupported-archive"]);
        assert_eq!(
            of("too-large"),
            [
                "archive-too-many-entries",
                "member-too-large",
                "archive-too-large",
                "ratio-bomb",
                "dictionary-too-large"
            ]
        );
        assert_eq!(of("bad-name"), ["path-too-long", "bad-name", "unsafe-path"]);
        assert_eq!(
            of("not-a-file"),
            ["link-or-device", "member-link", "member-not-file"]
        );
        assert_eq!(
            of("bad-set"),
            [
                "set-empty",
                "member-missing",
                "member-not-sibling",
                "member-duplicate",
                "member-shared",
                "member-ambiguous",
                "set-nested",
                "too-many-members",
                "too-many-sets",
                "not-one-game"
            ]
        );
        assert_eq!(of("too-many-files"), ["too-many-files", "too-deep"]);
        // A scan sees only the helper's problems, so it never gives these (GameData1.xml).
        for movers in ["duplicate", "no-space", "failed"] {
            assert!(of(movers).is_empty(), "{movers}");
        }
    }
}
