//! The three hashes of a staged file (ADR-048 A1: `sha1` required, `crc32` and `md5` as the
//! identification databases use them) as the wire carries them. The hashers stay in the helper
//! (`ruya_romimport::digest`).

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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_sha1_is_forty_lowercase_digits() {
        let h = Hashes {
            sha1: [0xab; 20],
            crc32: 1,
            md5: [0; 16],
        };
        assert_eq!(h.sha1_hex(), "ab".repeat(20));
        assert_eq!(hex(&[0, 15, 255]), "000fff");
    }
}
