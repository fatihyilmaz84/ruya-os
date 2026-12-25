//! The staging folder `<job>/` and the one copy loop. The helper names every staged file itself,
//! with a number (`<job>/1`, `<job>/2`, ...): no name from the drive or an archive is ever a path
//! here, so nothing can be written outside `<job>/` or over another file. The member names travel
//! on the wire, and `ruya-gamedata`'s mover gives them to the files it copies into the collection
//! (ADR-048 A11 point 4).
//!
//! [`copy`] is the one loop that writes ([`copy_hashed`] also hashes what it writes): it asks a
//! check before each piece, so every limit (a member's size, an archive's size, the compression ratio, the
//! free space) is counted on the bytes actually written, never on a header.

use std::cell::{RefCell, RefMut};
use std::collections::BTreeMap;
use std::io::{self, Read, Write};
use std::rc::Rc;

use crate::digest::{Digests, Hashing};
use crate::problem::{Failure, Problem};

/// The mode of a staged file (ADR-048 A11 point 4: 0640, the unit's `UMask=0027`), readable by
/// the staging group `ruya-romstage`, which `ruya-gamedata` is in.
pub const STAGED_MODE: u32 = 0o640;

/// The job's staging folder.
pub trait Stage {
    /// Create `<job>/<id>` (exclusively, [`STAGED_MODE`]) for writing.
    fn create(&mut self, id: u32) -> io::Result<Box<dyn Write>>;
    /// Remove `<job>/<id>`.
    fn remove(&mut self, id: u32) -> io::Result<()>;
    /// The bytes still free on the staging file system for this user.
    fn free_bytes(&self) -> io::Result<u64>;
}

/// Why a copy stopped.
#[derive(Debug)]
pub enum Halt {
    /// This file (or its archive) is refused; the job goes on.
    Problem(Problem),
    /// The job ends.
    Failure(Failure),
    /// The connection is gone (a progress message did not go out): the job ends without a word.
    Gone(io::Error),
}

#[derive(Debug)]
pub enum CopyError {
    Halt(Halt),
    /// Reading the source failed (the caller names it: a drive file is `unreadable`, an archive
    /// member `bad-archive`).
    Read(io::Error),
    /// Writing the staged file failed (`stage-failed`).
    Write(io::Error),
}

/// [`copy`], hashing what is written with `hashing`.
pub fn copy_hashed(
    src: &mut dyn Read,
    dst: &mut dyn Write,
    mut hashing: Hashing,
    check: &mut dyn FnMut(u64, u64) -> Result<(), Halt>,
) -> Result<(u64, Digests), CopyError> {
    let written = copy(src, dst, &mut |piece| hashing.update(piece), check)?;
    Ok((written, hashing.finish()))
}

/// Copy `src` to `dst`, giving `wrote` each piece once it is written; returns the bytes written.
/// `check(written, next)` runs before each piece is written, with the bytes written so far and the
/// piece's length; its `Err` stops the copy.
pub fn copy(
    src: &mut dyn Read,
    dst: &mut dyn Write,
    wrote: &mut dyn FnMut(&[u8]),
    check: &mut dyn FnMut(u64, u64) -> Result<(), Halt>,
) -> Result<u64, CopyError> {
    let mut buf = vec![0u8; 256 * 1024];
    let mut written = 0u64;
    loop {
        let n = match src.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(CopyError::Read(e)),
        };
        check(written, n as u64).map_err(CopyError::Halt)?;
        dst.write_all(&buf[..n]).map_err(CopyError::Write)?;
        wrote(&buf[..n]);
        written += n as u64;
    }
    dst.flush().map_err(CopyError::Write)?;
    Ok(written)
}

/// Read `src` to its end without keeping it (an archive entry that is not staged but stands in a
/// solid stream before others); `check` as for [`copy`]. Returns the bytes read.
pub fn drain(
    src: &mut dyn Read,
    check: &mut dyn FnMut(u64, u64) -> Result<(), Halt>,
) -> Result<u64, CopyError> {
    copy(src, &mut io::sink(), &mut |_| {}, check)
}

/// The free-space rule (ADR-048 A11 point 5): how many bytes may be written before the next look,
/// which leaves [`crate::limits::RESERVE_BYTES`] free: at most
/// [`crate::limits::SPACE_CHECK_BYTES`]. `no-space` when that is less than `next`.
pub fn space_left(stage: &dyn Stage, next: u64) -> Result<u64, Halt> {
    match stage.free_bytes() {
        Ok(free) => free
            .checked_sub(crate::limits::RESERVE_BYTES)
            .filter(|left| *left >= next)
            .map(|left| left.min(crate::limits::SPACE_CHECK_BYTES))
            .ok_or(Halt::Failure(Failure::NoSpace)),
        Err(_) => Err(Halt::Failure(Failure::StageFailed)),
    }
}

/// The staging of a scan (ADR-048 A16 point 2) and of a check, which have no staging folder (their
/// requests carry the drive's descriptor only): every call is refused, so a scan that tried to stage
/// would end `stage-failed` instead of writing anything.
#[derive(Debug, Clone, Copy, Default)]
pub struct NoStage;

impl NoStage {
    fn refused() -> io::Error {
        io::Error::new(
            io::ErrorKind::PermissionDenied,
            "this request stages nothing",
        )
    }
}

impl Stage for NoStage {
    fn create(&mut self, _id: u32) -> io::Result<Box<dyn Write>> {
        Err(NoStage::refused())
    }

    fn remove(&mut self, _id: u32) -> io::Result<()> {
        Err(NoStage::refused())
    }

    fn free_bytes(&self) -> io::Result<u64> {
        Err(NoStage::refused())
    }
}

/// A staging folder in memory (the tests). Clones share the files, so a test keeps one to look.
#[derive(Debug, Clone)]
pub struct MemoryStage(Rc<RefCell<Memory>>);

/// What a [`MemoryStage`] holds.
#[derive(Debug, Default)]
pub struct Memory {
    pub files: BTreeMap<u32, Vec<u8>>,
    pub free: u64,
    /// The create of this id fails (a test of `stage-failed`).
    pub fail_at: Option<u32>,
    /// Every `create` asked, a removed file included (a scan asks none, ADR-048 A16 point 11).
    pub creates: u32,
}

impl MemoryStage {
    pub fn new() -> MemoryStage {
        MemoryStage(Rc::new(RefCell::new(Memory {
            free: u64::MAX,
            ..Memory::default()
        })))
    }

    pub fn memory(&self) -> RefMut<'_, Memory> {
        self.0.borrow_mut()
    }
}

impl Default for MemoryStage {
    fn default() -> Self {
        MemoryStage::new()
    }
}

/// A file of a [`MemoryStage`] being written.
struct MemoryFile {
    memory: Rc<RefCell<Memory>>,
    id: u32,
}

impl Write for MemoryFile {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        let mut m = self.memory.borrow_mut();
        let used = buf.len() as u64;
        if m.free < used {
            return Err(io::Error::other("no space"));
        }
        m.free -= used;
        m.files.entry(self.id).or_default().extend_from_slice(buf);
        Ok(buf.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl Stage for MemoryStage {
    fn create(&mut self, id: u32) -> io::Result<Box<dyn Write>> {
        let mut m = self.0.borrow_mut();
        m.creates += 1;
        if m.fail_at == Some(id) {
            return Err(io::Error::other("the create fails"));
        }
        if m.files.contains_key(&id) {
            return Err(io::ErrorKind::AlreadyExists.into());
        }
        m.files.insert(id, Vec::new());
        Ok(Box::new(MemoryFile {
            memory: Rc::clone(&self.0),
            id,
        }))
    }

    fn remove(&mut self, id: u32) -> io::Result<()> {
        let mut m = self.0.borrow_mut();
        if let Some(bytes) = m.files.remove(&id) {
            m.free = m.free.saturating_add(bytes.len() as u64);
        }
        Ok(())
    }

    fn free_bytes(&self) -> io::Result<u64> {
        Ok(self.0.borrow().free)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_copy_hashes_what_it_writes_and_asks_before_each_piece() {
        let data = vec![7u8; 600 * 1024];
        let mut out = Vec::new();
        let mut asked = Vec::new();
        let systems =
            ruya_systems::Systems::parse(ruya_systems::IMAGE_SYSTEMS).expect("the image's file");
        let hashing = Hashing::new(&systems, "");
        let (n, h) = copy_hashed(&mut data.as_slice(), &mut out, hashing, &mut |w, next| {
            asked.push((w, next));
            Ok(())
        })
        .expect("copy");
        assert_eq!(n, data.len() as u64);
        assert_eq!(out, data);
        assert_eq!(h.whole, crate::digest::of(&data));
        assert_eq!(asked[0], (0, 256 * 1024));
        assert_eq!(asked.iter().map(|(_, n)| n).sum::<u64>(), data.len() as u64);
    }

    #[test]
    fn a_check_that_says_no_stops_before_the_piece_is_written() {
        let data = vec![1u8; 300 * 1024];
        let mut out = Vec::new();
        let r = copy(&mut data.as_slice(), &mut out, &mut |_| {}, &mut |w, _| {
            if w > 0 {
                Err(Halt::Problem(Problem::MemberTooLarge))
            } else {
                Ok(())
            }
        });
        assert!(matches!(
            r,
            Err(CopyError::Halt(Halt::Problem(Problem::MemberTooLarge)))
        ));
        assert_eq!(out.len(), 256 * 1024);
    }

    #[test]
    fn space_is_kept_free() {
        let stage = MemoryStage::new();
        stage.memory().free = crate::limits::RESERVE_BYTES + 10;
        assert!(matches!(space_left(&stage, 10), Ok(10)));
        assert!(matches!(
            space_left(&stage, 11),
            Err(Halt::Failure(Failure::NoSpace))
        ));
        stage.memory().free = u64::MAX;
        let most = crate::limits::SPACE_CHECK_BYTES;
        assert!(matches!(space_left(&stage, 1), Ok(n) if n == most));
    }
}
