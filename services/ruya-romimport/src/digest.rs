//! The three hashes of every staged file (ADR-048 A1: `sha1` required, `crc32` and `md5` as the
//! identification databases use them), computed in one pass while the file is written. They only
//! preview identification: `ruya-gamedata` hashes again while it copies a file into the
//! collection (A11 point 4).
//!
//! A file of a system with a copier-header rule (ADR-048 A23) is hashed twice in that one pass,
//! whole and from the byte after the rule's header: only its last byte tells its length, and an
//! archive's declared size is never trusted, so which of the two is the dump is known at the end
//! (`ruya_systems::Systems::header_len`, the one rule, which the mover asks too).

use md5::Md5;
use sha1::{Digest, Sha1};

pub use ruya_romimport_wire::hashes::{hex, Hashes};
use ruya_romimport_wire::wire::Reading;
use ruya_systems::{after_header, Systems};

/// The three hashes of a stream, fed in pieces.
#[derive(Clone, Default)]
struct Three {
    sha1: Sha1,
    crc32: crc32fast::Hasher,
    md5: Md5,
}

impl Three {
    fn update(&mut self, bytes: &[u8]) {
        self.sha1.update(bytes);
        self.crc32.update(bytes);
        self.md5.update(bytes);
    }

    fn finish(self) -> Hashes {
        Hashes {
            sha1: self.sha1.finalize().into(),
            crc32: self.crc32.finalize(),
            md5: self.md5.finalize().into(),
        }
    }
}

/// The hashes of a staged file.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Digests {
    /// Of every byte: a set member's, and any file's without a copier header.
    pub whole: Hashes,
    /// Of the bytes after its copier header; `None`: it has none.
    pub body: Option<Hashes>,
}

impl Digests {
    /// The hashes of the dump of a file that is an entry of its own (ADR-048 A23 point 1).
    pub fn dump(&self) -> Hashes {
        self.body.unwrap_or(self.whole)
    }
}

/// A file being hashed under its system's copier-header rule (module docs).
pub struct Hashing<'a> {
    systems: &'a Systems,
    system: &'a str,
    whole: Three,
    /// The bytes the rule skips, and the hashes of those after them; `None` without a rule.
    body: Option<(u64, Three)>,
    read: u64,
}

impl<'a> Hashing<'a> {
    /// `system`: the one the file's name gives it, `""` for none.
    pub fn new(systems: &'a Systems, system: &'a str) -> Hashing<'a> {
        Hashing {
            systems,
            system,
            whole: Three::default(),
            body: systems
                .header(system)
                .map(|h| (u64::from(h.size), Three::default())),
            read: 0,
        }
    }

    pub fn update(&mut self, bytes: &[u8]) {
        self.whole.update(bytes);
        if let Some((header, body)) = &mut self.body {
            body.update(after_header(bytes, self.read, *header));
        }
        self.read += bytes.len() as u64;
    }

    pub fn finish(self) -> Digests {
        let headered = self.systems.header_len(self.system, self.read) > 0;
        Digests {
            whole: self.whole.finish(),
            body: self
                .body
                .filter(|_| headered)
                .map(|(_, body)| body.finish()),
        }
    }
}

/// The SHA-1 of a file after each of some headers, in one pass (a check, ADR-048 A42.11): the mover's
/// readings of a file it copies in (`ruya_gamedata::mover::copy_hashing`), by the same
/// `ruya_systems::after_header`.
pub struct Readings {
    shas: Vec<(u32, Sha1)>,
    read: u64,
}

impl Readings {
    pub fn after(headers: impl IntoIterator<Item = u32>) -> Readings {
        Readings {
            shas: headers.into_iter().map(|h| (h, Sha1::new())).collect(),
            read: 0,
        }
    }

    pub fn update(&mut self, bytes: &[u8]) {
        for (header, sha) in &mut self.shas {
            sha.update(after_header(bytes, self.read, u64::from(*header)));
        }
        self.read += bytes.len() as u64;
    }

    /// In the headers' order.
    pub fn finish(self) -> Vec<Reading> {
        let reading = |(header, sha): (u32, Sha1)| Reading {
            header,
            sha1: sha.finalize().into(),
        };
        self.shas.into_iter().map(reading).collect()
    }
}

/// The hashes of `bytes` at once, all of them.
pub fn of(bytes: &[u8]) -> Hashes {
    let mut h = Three::default();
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
        let mut h = Three::default();
        h.update(b"a");
        h.update(b"bc");
        assert_eq!(h.finish(), of(b"abc"));
    }

    /// Each reading is of the bytes after its header, however the file comes in pieces.
    #[test]
    fn readings_in_pieces_are_of_the_bytes_after_each_header() {
        let file: Vec<u8> = (0..=255).cycle().take(1500).collect();
        for piece in [1, 16, 100, 512, 1500] {
            let mut readings = Readings::after([0, 16, 512]);
            file.chunks(piece).for_each(|p| readings.update(p));
            let want = [0, 16, 512].map(|header: u32| Reading {
                header,
                sha1: of(&file[header as usize..]).sha1,
            });
            assert_eq!(readings.finish(), want, "in pieces of {piece}");
        }
    }

    /// The digests of `bytes` as a file of `system` (the image's table), fed in pieces of `piece`.
    fn digests(system: &str, bytes: &[u8], piece: usize) -> Digests {
        let systems = Systems::parse(ruya_systems::IMAGE_SYSTEMS).expect("the image's file parses");
        let mut h = Hashing::new(&systems, system);
        bytes.chunks(piece).for_each(|p| h.update(p));
        h.finish()
    }

    /// ADR-048 A23: all three hashes of a headered dump are its body's, whatever pieces it is read
    /// in (one that ends inside the header, at its end, past it); the whole file's stay beside them.
    #[test]
    fn a_headered_dump_hashes_as_its_body() {
        let body: Vec<u8> = (0..1024u32).map(|i| (i % 251) as u8).collect();
        let mut file = vec![0xaa; 512];
        file.extend_from_slice(&body);
        for piece in [100, 512, 1000, 4096] {
            let d = digests("snes", &file, piece);
            assert_eq!(d.body, Some(of(&body)), "pieces of {piece}");
            assert_eq!(d.dump(), of(&body));
            assert_eq!(d.whole, of(&file));
        }
    }

    /// The rows of RUY-1977, on synthetic files with each format's magic: a headered file hashes as
    /// its body; a headerless one, one with the magic off the size grid and one of the header's
    /// bytes or fewer hash whole.
    #[test]
    fn the_headers_of_nes_fds_7800_and_lynx_are_left_out_on_their_size_grids() {
        for (system, magic, header, body) in [
            ("nes", &b"NES\x1a"[..], 16, 24 * 1024),
            ("fds", b"FDS\x1a", 16, 2 * 65500),
            ("atari7800", b"\x01ATARI7800", 128, 32 * 1024),
            ("lynx", b"LYNX", 64, 128 * 1024),
        ] {
            let body: Vec<u8> = (0..body).map(|i: u32| (i % 251) as u8).collect();
            let mut file = magic.to_vec();
            file.resize(header, 0);
            file.extend_from_slice(&body);
            let d = digests(system, &file, 1000);
            assert_eq!(d.body, Some(of(&body)), "{system}: headered");
            let off_grid = &file[..file.len() - 1];
            for (bytes, what) in [
                (&body[..], "headerless"),
                (off_grid, "the magic off the grid"),
                (&file[..header], "the header alone"),
                (&file[..header - 1], "shorter than the header"),
            ] {
                let d = digests(system, bytes, 1000);
                assert_eq!(d.body, None, "{system}: {what}");
                assert_eq!(d.dump(), of(bytes), "{system}: {what}");
            }
        }
    }

    /// No header: the body alone, a length off the grid, the header's bytes alone, another system,
    /// no system.
    #[test]
    fn a_file_without_a_header_hashes_whole() {
        let bytes = vec![7u8; 1536];
        for (system, len) in [
            ("snes", 1024),
            ("snes", 1000),
            ("snes", 512),
            ("snes", 0),
            ("gb", 1536),
            ("", 1536),
        ] {
            let d = digests(system, &bytes[..len], 300);
            assert_eq!(d.body, None, "{system:?} {len}");
            assert_eq!(d.dump(), of(&bytes[..len]), "{system:?} {len}");
        }
    }
}
