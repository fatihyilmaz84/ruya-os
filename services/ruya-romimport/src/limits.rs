//! The numbers of one import job (ADR-048 A11 point 5). Every refusal they cause is a named
//! [`crate::problem::Problem`]. The counts and sizes a job checks are a [`Limits`], always
//! [`Limits::A11`] in the helper; the tests run the same code with small numbers, because a
//! 32 GiB archive is no host fixture. The name, path and depth caps are the wire's too and stay
//! constants.

use std::time::Duration;

// The caps the wire shares (RUY-1475): `ruya-romimport-wire` holds the one copy.
pub use ruya_romimport_wire::limits::{MAX_MEMBERS, MAX_NAME, MAX_PATH};

/// The counts and sizes of one job.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Limits {
    /// [`MAX_WALKED`].
    pub walked: usize,
    /// [`MAX_ARCHIVE_ENTRIES`].
    pub archive_entries: usize,
    /// [`MAX_MEMBER_BYTES`].
    pub member_bytes: u64,
    /// [`MAX_ARCHIVE_BYTES`].
    pub archive_bytes: u64,
    /// [`MAX_RATIO`].
    pub ratio: u64,
    /// [`MAX_DESCRIPTOR_TEXT`].
    pub descriptor_text: u64,
}

impl Limits {
    /// ADR-048 A11 point 5: what the helper runs with.
    pub const A11: Limits = Limits {
        walked: MAX_WALKED,
        archive_entries: MAX_ARCHIVE_ENTRIES,
        member_bytes: MAX_MEMBER_BYTES,
        archive_bytes: MAX_ARCHIVE_BYTES,
        ratio: MAX_RATIO,
        descriptor_text: MAX_DESCRIPTOR_TEXT,
    };
}

/// Entries (files and folders) the walk of the drive looks at.
pub const MAX_WALKED: usize = 100_000;
/// Folder levels below the drive's root (and below an archive's root) that are read.
pub const MAX_DEPTH: usize = 16;
/// Entries (files and folders) in one archive.
pub const MAX_ARCHIVE_ENTRIES: usize = 4096;
/// Bytes staged for one file, loose on the drive or a member of an archive, counted as they are
/// written.
pub const MAX_MEMBER_BYTES: u64 = 16 << 30;
/// Bytes unpacked from one archive, counted as they are written.
pub const MAX_ARCHIVE_BYTES: u64 = 32 << 30;
/// The highest compression ratio of a member: bytes written per byte read from the archive.
pub const MAX_RATIO: u64 = 1000;
/// The largest LZMA or LZMA2 dictionary of a 7z archive.
pub const MAX_DICTIONARY: u64 = 64 << 20;
/// What the staging file system keeps free (ADR-048 A11 point 5: 2 GiB on /var; the one value,
/// shared with ruya-gamedata's mover).
pub const RESERVE_BYTES: u64 = ruya_ids::ROM_RESERVE_BYTES;
/// The largest set descriptor (cue, gdi, m3u) read; a 99-track cue is about 10 KiB.
pub const MAX_DESCRIPTOR: u64 = 64 << 10;
/// The descriptor bytes a job holds at once: one folder's, and those of an archive in it, from
/// when they are staged until the folder's sets are recognised. It keeps a folder of thousands of
/// cues under `MemoryMax`; 4 MiB is about 400 cues of 99 tracks in one folder.
pub const MAX_DESCRIPTOR_TEXT: u64 = 4 << 20;
/// The names in one set's folder that a check looks at: its members, and what other systems and the
/// player leave beside each file.
pub const MAX_CHECK_NAMES: usize = 4 * MAX_MEMBERS;
/// The wall clock of listing one set's folder in a check.
pub const CHECK_LIST_TIME: Duration = Duration::from_secs(30);
/// The wall clock of the walk (names and sizes only; the unit's `RuntimeMaxSec=1h` bounds the
/// whole request).
pub const WALK_TIME: Duration = Duration::from_secs(600);
/// The largest 7z header (the archive's file list) read; 4096 entries with long names fit in
/// well under 1 MiB.
pub const MAX_7Z_HEADER: u64 = 4 << 20;
/// Free space is looked at before each file and again after this many bytes of it were written, or
/// as many as were free above [`RESERVE_BYTES`] when that is less: the reserve is never written
/// into between two looks, and an import that just fits is not refused.
pub const SPACE_CHECK_BYTES: u64 = 256 << 20;
/// Progress is told at most this often.
pub const PROGRESS_EVERY: Duration = Duration::from_secs(1);
/// The longest archive comment a ROM zip may have (TorrentZip's is 22 bytes; RUY-1868). A zip
/// with a longer one, or with anything after it, is refused (`bad-archive`).
pub const MAX_ZIP_COMMENT: u16 = 1024;
/// Problems journalled per request, each with the entry it is about (RUY-1868); the rest are
/// counted in the request's end line only, so a drive of broken names cannot flood the journal.
pub const MAX_JOURNALLED_PROBLEMS: u32 = 256;
