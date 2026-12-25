//! Opening a package given on the command line: a folder, or a `.play.zip` file.

use crate::report::{items, Item, Stop};
use ruya_play_format::{FolderSource, Source, ZipSource};
use std::path::{Path, PathBuf};

/// Why a package could not be opened.
pub enum OpenError {
    /// The command cannot go on (missing path, unreadable file).
    Stop(Stop),
    /// The container itself is damaged: the crates' own problems.
    Problems(Vec<Item>),
}

impl From<Stop> for OpenError {
    fn from(s: Stop) -> Self {
        OpenError::Stop(s)
    }
}

/// An opened package.
pub struct Opened {
    /// Where it was read from.
    pub path: PathBuf,
    /// True for a folder, false for a zip file.
    pub is_dir: bool,
    /// Size of the zip file (0 for a folder).
    pub file_bytes: u64,
    /// The one reader both forms share.
    pub source: Box<dyn Source>,
}

/// Move the finished zip `tmp` over `out`. A move that fails takes `tmp` along: a leftover would
/// look like a package.
pub fn put_in_place(tmp: &Path, out: &Path) -> Result<(), Stop> {
    std::fs::rename(tmp, out).map_err(|e| {
        let _ = std::fs::remove_file(tmp);
        Stop::io("cannot write", out, &e)
    })
}

/// [`put_in_place`] for a zip nothing has read yet: one the format's reader refuses is removed and
/// its problems returned, and `out` stays as it was.
pub fn check_and_put_in_place(tmp: &Path, out: &Path) -> Result<(), OpenError> {
    if let Err(e) = open(&tmp.to_string_lossy()) {
        let _ = std::fs::remove_file(tmp);
        return Err(e);
    }
    Ok(put_in_place(tmp, out)?)
}

/// Open `path` as a folder or a zip file.
pub fn open(path: &str) -> Result<Opened, OpenError> {
    let p = Path::new(path);
    let meta = std::fs::metadata(p).map_err(|e| Stop::io("cannot open", p, &e))?;
    if meta.is_dir() {
        return Ok(Opened {
            path: p.to_path_buf(),
            is_dir: true,
            file_bytes: 0,
            source: Box::new(FolderSource::new(p)),
        });
    }
    let file = std::fs::File::open(p).map_err(|e| Stop::io("cannot open", p, &e))?;
    let source = ZipSource::new(file).map_err(|problems| OpenError::Problems(items(&problems)))?;
    Ok(Opened {
        path: p.to_path_buf(),
        is_dir: false,
        file_bytes: meta.len(),
        source: Box::new(source),
    })
}
