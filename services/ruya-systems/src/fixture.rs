//! Files built for tests (feature `fixtures`, and this crate's own tests): the one copy of an
//! xdvdfs partition's layout that the import helper's and the mover's tests file by signature
//! (ADR-048 A18, RUY-1899), and the real-shaped games of four systems, a CHD container and a live
//! USB stick's boot tree that judge ADR-048 A20 (RUY-1871). Never in an image binary.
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

/// `len` bytes, zero but for `pieces` (offset, bytes).
fn shaped(len: usize, pieces: &[(usize, &[u8])]) -> Vec<u8> {
    let mut out = vec![0u8; len];
    for (at, bytes) in pieces {
        out[*at..*at + bytes.len()].copy_from_slice(bytes);
    }
    out
}

// Real-shaped games of four systems (ADR-048 A20 point 10): each carries what its format starts
// with, so the image's systems file and its signatures judge them as a drive's real games.

/// An iNES cartridge (nesdev wiki, "iNES"): `NES` 0x1a, one 16 KiB PRG bank, one 8 KiB CHR bank.
pub fn nes_rom(tag: &str) -> Vec<u8> {
    let mut rom = shaped(16 + 16384 + 8192, &[(0, b"NES\x1a\x01\x01")]);
    rom[16..16 + tag.len()].copy_from_slice(tag.as_bytes());
    rom
}

/// A Game Boy Advance cartridge header (GBATEK, "GBA Cartridge Header"): the title at 0xa0 and
/// the fixed value 0x96 at 0xb2, in a 32 KiB image.
pub fn gba_rom(tag: &str) -> Vec<u8> {
    let title = tag.as_bytes();
    shaped(
        32 * 1024,
        &[(0xa0, &title[..title.len().min(12)]), (0xb2, &[0x96])],
    )
}

/// A Sega Saturn data track in cooked 2048-byte sectors: the System ID's hardware identifier
/// `SEGA SEGASATURN ` at sector 0 (Sega, ST-040-R4-051795), two sectors. The image's table signs
/// it as `saturn`.
pub fn saturn_disc(tag: &str) -> Vec<u8> {
    shaped(
        2 * 2048,
        &[(0, b"SEGA SEGASATURN "), (0x20, tag.as_bytes())],
    )
}

/// A GameCube disc header (YAGCD section 13): the DVD magic word 0xc2339f3d at 0x1c, in a
/// 4 KiB image. The image's table signs it as `gamecube`.
pub fn gamecube_disc(tag: &str) -> Vec<u8> {
    shaped(
        4096,
        &[
            (0, b"GRUY01"),
            (0x1c, &[0xc2, 0x33, 0x9f, 0x3d]),
            (0x20, tag.as_bytes()),
        ],
    )
}

/// A CHD container's first bytes (MAME `src/lib/util/chd.h`): the tag [`crate::CHD_MAGIC`], the
/// header length and version 5 (big-endian), in a 1 KiB file.
pub fn chd_container(tag: &str) -> Vec<u8> {
    shaped(
        1024,
        &[
            (0, crate::CHD_MAGIC),
            (8, &[0, 0, 0, 124, 0, 0, 0, 5]),
            (0x80, tag.as_bytes()),
        ],
    )
}

// A live USB stick's boot tree (the owner's report of 2026-12-17, RUY-1871): none is a game, and
// each extension but `.md` is one the import used to take for a disc image.

/// `isolinux.bin` (the ISOLINUX boot loader, syslinux): x86 code (`cli`, a far jump) and its name,
/// 2 KiB.
pub fn isolinux_bin() -> Vec<u8> {
    shaped(
        2048,
        &[(0, &[0xfa, 0xea, 0x40, 0x7c]), (0x40, b"ISOLINUX 6.04")],
    )
}

/// `kernel.img`: an x86 Linux bzImage (Linux, Documentation/arch/x86/boot.rst): `MZ` at 0, the boot
/// sector's 0x55 0xaa at 0x1fe, the setup header's `HdrS` at 0x202, 8 KiB.
pub fn kernel_img() -> Vec<u8> {
    shaped(
        8192,
        &[(0, b"MZ"), (0x1fe, &[0x55, 0xaa]), (0x202, b"HdrS")],
    )
}

/// `pxeboot.img`: a gzip-compressed initramfs (RFC 1952: 0x1f 0x8b, method 8), 4 KiB.
pub fn pxeboot_img() -> Vec<u8> {
    shaped(4096, &[(0, &[0x1f, 0x8b, 0x08, 0x00])])
}

/// `efi/boot.img`: a FAT12 EFI system partition image (Microsoft FAT specification: the jump
/// `eb 3c 90`, the OEM name, `FAT12   ` at 0x36, 0x55 0xaa at 0x1fe), 8 KiB.
pub fn efi_boot_img() -> Vec<u8> {
    shaped(
        8192,
        &[
            (0, &[0xeb, 0x3c, 0x90]),
            (3, b"mkfs.fat"),
            (0x36, b"FAT12   "),
            (0x1fe, &[0x55, 0xaa]),
        ],
    )
}

/// A Linux live ISO: an ISO 9660 primary volume descriptor at sector 16 (ECMA-119 8.4: type 1,
/// `CD001`, version 1, the system identifier `LINUX` padded with spaces, the volume identifier),
/// and the ISOLINUX loader's name in the root's area, 36 KiB. No system's signature holds.
pub fn linux_iso() -> Vec<u8> {
    let mut system_id = [b' '; 32];
    system_id[..5].copy_from_slice(b"LINUX");
    let mut volume_id = [b' '; 32];
    volume_id[..17].copy_from_slice(b"Fedora-WS-Live-44");
    let pvd = 16 * 2048;
    shaped(
        18 * 2048,
        &[
            (pvd, &[0x01]),
            (pvd + 1, b"CD001"),
            (pvd + 6, &[0x01]),
            (pvd + 8, &system_id),
            (pvd + 40, &volume_id),
            (17 * 2048, b"isolinux"),
        ],
    )
}
