//! Disc images built for tests (feature `fixtures`, and this crate's own tests): the one copy of an
//! xdvdfs partition's layout that the import helper's and the mover's tests file by signature
//! (ADR-048 A18, RUY-1899). Never in an image binary.
//!
//! The layout (xboxdevwiki, "XDVDFS"): the volume descriptor at sector 32 (0x10000) starts with
//! `MICROSOFT*XBOX*MEDIA`, the root directory table's sector (u32 LE) at 0x14 and its size (u32 LE)
//! at 0x18; a directory record is left and right subtree offsets (u16 LE), start sector and size
//! (u32 LE), attributes and name length (u8), the name, padded to 4 bytes with 0xff, no record
//! across a sector, 0xff to the sector's end. An Xbox game boots `default.xbe` (xboxdevwiki, "Xbe"),
//! an Xbox 360 game `default.xex` (Free60, "XEX").

use crate::signature::{XDVDFS_DESCRIPTOR, XDVDFS_SECTOR};
use crate::XDVDFS_MAGIC;

/// The root directory's sector in [`xiso`] (the owner's xiso has its root there).
pub const XISO_ROOT_SECTOR: u32 = 0x108;

/// One directory record: zero subtree pointers, a start sector and size, the name, 0xff alignment
/// padding.
pub fn xdvdfs_record(name: &str) -> Vec<u8> {
    let mut r = vec![0, 0, 0, 0, 0x30, 0, 0, 0, 0, 0x10, 0, 0, 0x20];
    r.push(name.len() as u8);
    r.extend(name.as_bytes());
    while !r.len().is_multiple_of(4) {
        r.push(0xff);
    }
    r
}

/// A root directory: the records of each sector, each sector padded with 0xff.
pub fn xdvdfs_root(sectors: &[&[&str]]) -> Vec<u8> {
    let mut out = Vec::new();
    for names in sectors {
        for name in *names {
            out.extend(xdvdfs_record(name));
        }
        out.resize(out.len().next_multiple_of(XDVDFS_SECTOR), 0xff);
    }
    out
}

/// The volume descriptor's first bytes: the magic, then the root's sector and size.
pub fn xdvdfs_descriptor(sector: u32, root_len: u32) -> Vec<u8> {
    let mut descriptor = XDVDFS_MAGIC.to_vec();
    descriptor.extend(sector.to_le_bytes());
    descriptor.extend(root_len.to_le_bytes());
    descriptor
}

/// An xiso (the partition at base 0) whose root, at [`XISO_ROOT_SECTOR`], holds `names` in one
/// sector; the image ends right after the root (542,720 bytes), zero elsewhere. With
/// `default.xbe` among the names the image's systems file it as `xbox`.
pub fn xiso(names: &[&str]) -> Vec<u8> {
    let dir = xdvdfs_root(&[names]);
    let start = XISO_ROOT_SECTOR as usize * XDVDFS_SECTOR;
    let mut image = vec![0u8; start + dir.len()];
    let descriptor = xdvdfs_descriptor(XISO_ROOT_SECTOR, dir.len() as u32);
    let at = XDVDFS_DESCRIPTOR as usize;
    image[at..at + descriptor.len()].copy_from_slice(&descriptor);
    image[start..].copy_from_slice(&dir);
    image
}
