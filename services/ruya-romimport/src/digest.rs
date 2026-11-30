//! The three hashes of every staged file (ADR-048 A1: `sha1` required, `crc32` and `md5` as the
//! identification databases use them), computed in one pass while the file is written. They only
//! preview identification: `ruya-gamedata` hashes again while it copies a file into the
//! collection (A11 point 4).

use md5::Md5;
use sha1::{Digest, Sha1};

/// A file's hashes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct Hashes {
    pub sha1: [u8; 20],
    pub crc32: u32,
    pub md5: [u8; 16],
}

impl Hashes {
    /// The SHA-1 as the collection keys it (40 lowercase hex digits, `ruya_ids::valid_sha1`).
    pub fn sha1_hex(&self) -> String {
        hex(&self.sha1)
    }
}

/// Lowercase hex.
pub fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write as _;
    bytes.iter().fold(String::new(), |mut s, b| {
        let _ = write!(s, "{b:02x}");
        s
    })
}

/// The three hashes of a stream, fed in pieces.
#[derive(Clone, Default)]
pub struct Hashing {
    sha1: Sha1,
    crc32: crc32fast::Hasher,
    md5: Md5,
}

impl Hashing {
    pub fn new() -> Hashing {
        Hashing::default()
    }

    pub fn update(&mut self, bytes: &[u8]) {
        self.sha1.update(bytes);
        self.crc32.update(bytes);
        self.md5.update(bytes);
    }

    pub fn finish(self) -> Hashes {
        Hashes {
            sha1: self.sha1.finalize().into(),
            crc32: self.crc32.finalize(),
            md5: self.md5.finalize().into(),
        }
    }
}

/// The hashes of `bytes` at once.
pub fn of(bytes: &[u8]) -> Hashes {
    let mut h = Hashing::new();
    h.update(bytes);
    h.finish()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_known_values_of_abc() {
        let h = of(b"abc");
        assert_eq!(h.sha1_hex(), "a9993e364706816aba3e25717850c26c9cd0d89d");
        assert_eq!(h.crc32, 0x352441c2);
        assert_eq!(hex(&h.md5), "900150983cd24fb0d6963f7d28e17f72");
    }

    #[test]
    fn pieces_hash_as_the_whole() {
        let mut h = Hashing::new();
        h.update(b"a");
        h.update(b"bc");
        assert_eq!(h.finish(), of(b"abc"));
    }
}
