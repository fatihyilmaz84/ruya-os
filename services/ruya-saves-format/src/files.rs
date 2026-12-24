//! What the readers need of a folder: names, sizes, small files and hashes, each by its name below
//! one open folder. [`Dir`] is the real one (every step from the folder's own handle, no link
//! followed, a FIFO or a device refused without blocking); the tests have one in memory
//! ([`crate::fixture`]).

use std::io;
use std::path::Path;

use ruya_fs::walk::ScanSource;
use ruya_fs::{Dir, Kind};

/// The reads below one folder. A path is names joined by `/`; [`ScanSource`] lists and weighs.
pub trait Files: ScanSource {
    /// What `path` is, a link told as a link; `None` when nothing is there.
    fn kind(&self, path: &str) -> io::Result<Option<Kind>>;

    /// The bytes of the regular file `path`. `NotFound`, `InvalidInput` (a link, a folder, a FIFO) or
    /// `InvalidData` (more than `limit` bytes, which are not read) when it has none to give.
    fn read(&self, path: &str, limit: u64) -> io::Result<Vec<u8>>;

    /// The SHA-256 of the regular file `path`, lowercase, and its size, read in chunks; `None` when it
    /// has more than `limit` bytes. Errors as [`Self::read`].
    fn hash(&self, path: &str, limit: u64) -> io::Result<Option<(String, u64)>>;
}

/// Whether `e`, an error of [`Files::read`] or [`Files::hash`], says that there is no such file to give:
/// nothing, a link, a folder, one that is too big. Any other error says nothing of what is there.
pub fn is_no_file(e: &io::Error) -> bool {
    matches!(
        e.kind(),
        io::ErrorKind::NotFound
            | io::ErrorKind::InvalidInput
            | io::ErrorKind::InvalidData
            | io::ErrorKind::NotADirectory
    )
}

impl Files for Dir {
    fn kind(&self, path: &str) -> io::Result<Option<Kind>> {
        Dir::kind(self, Path::new(path))
    }

    fn read(&self, path: &str, limit: u64) -> io::Result<Vec<u8>> {
        Dir::read(self, Path::new(path), limit)
    }

    fn hash(&self, path: &str, limit: u64) -> io::Result<Option<(String, u64)>> {
        ruya_play_format::sha256_of(&mut self.open_file(Path::new(path))?, limit)
    }
}
