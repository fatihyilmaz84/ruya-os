//! Files built for tests (feature `fixtures`, and this crate's own tests): the one copy of an
//! xdvdfs partition's layout that the import helper's and the mover's tests file by signature
//! (ADR-048 A18, RUY-1899), the iso9660 discs of the PlayStation, PS2 and PSP that the iso9660
//! lookup files (A19, RUY-1900), and the real-shaped games of four systems, a CHD container and a
//! live USB stick's boot tree that judge ADR-048 A20 (RUY-1871). Never in an image binary.
//!
//! The layout (xboxdevwiki, "XDVDFS"): the volume descriptor at sector 32 (0x10000) starts with
//! `MICROSOFT*XBOX*MEDIA`, the root directory table's sector (u32 LE) at 0x14 and its size (u32 LE)
//! at 0x18; a directory record is left and right subtree offsets (u16 LE), start sector and size
//! (u32 LE), attributes and name length (u8), the name, padded to 4 bytes with 0xff, no record
//! across a sector, 0xff to the sector's end. An Xbox game boots `default.xbe` (xboxdevwiki, "Xbe"),
//! an Xbox 360 game `default.xex` (Free60, "XEX").

use crate::signature::{CD_SYNC, XDVDFS_DESCRIPTOR, XDVDFS_SECTOR};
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

// ISO 9660 discs (ADR-048 A19, RUY-1900). The layout (ECMA-119): logical blocks of 2048 bytes,
// blocks 0-15 the system area (zero here), the primary volume descriptor at block 16 (8.4: type 1,
// `CD001`, version 1, the system identifier at 8, the volume space size at 80, the logical block
// size at 128, the root directory record at 156), the set terminator at 17 (8.3: type 255), the
// root directory at [`ISO_ROOT_LBA`]; a directory record (9.1) is its length, the extent's block
// and data length (both-endian), the flags at 25 (bit 1: a directory), the name's length at 32
// and the name at 33, padded to an even length, never across a block. The CD framings are
// ECMA-130 section 14 and CD-ROM XA, as the Saturn rows' (`signature.rs`).

/// How an iso9660 fixture's logical blocks are framed on the disc.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Framing {
    /// 2048-byte sectors: a `.iso` of a DVD or a cooked CD.
    Cooked,
    /// 2352-byte raw sectors, Mode 1: sync, header (mode 1), the block at 16.
    Mode1,
    /// 2352-byte raw sectors, Mode 2 Form 1: sync, header (mode 2), an 8-byte subheader, the block
    /// at 24 (a PlayStation `.bin`).
    Mode2Form1,
}

impl Framing {
    /// The three framings, in the order the lookup tries them.
    pub const ALL: [Framing; 3] = [Framing::Cooked, Framing::Mode1, Framing::Mode2Form1];

    /// A sector's size on the disc.
    pub fn sector(self) -> usize {
        match self {
            Framing::Cooked => ISO_BLOCK,
            _ => 2352,
        }
    }

    /// Where a sector's 2048 data bytes start.
    pub fn data(self) -> usize {
        match self {
            Framing::Cooked => 0,
            Framing::Mode1 => 16,
            Framing::Mode2Form1 => 24,
        }
    }

    /// Where logical block `lba`'s byte `at` is in the image.
    pub fn at(self, lba: u32, at: usize) -> usize {
        lba as usize * self.sector() + self.data() + at
    }
}

/// An iso9660 logical block.
pub const ISO_BLOCK: usize = 2048;
/// The root directory's block in [`iso9660`].
pub const ISO_ROOT_LBA: u32 = 18;
/// Where the primary volume descriptor's root directory record is (ECMA-119 8.4.18).
pub const ISO_ROOT_RECORD: usize = 156;

fn both_endian_u32(v: u32) -> [u8; 8] {
    let mut out = [0u8; 8];
    out[..4].copy_from_slice(&v.to_le_bytes());
    out[4..].copy_from_slice(&v.to_be_bytes());
    out
}

/// One directory record (ECMA-119 9.1): `name` as it is on the disc (`SYSTEM.CNF;1`, or 0x00 and
/// 0x01 for the root's `.` and `..`), its extent at block `lba`, `len` bytes long.
pub fn iso_record(name: &[u8], dir: bool, lba: u32, len: u32) -> Vec<u8> {
    let mut r = vec![0u8; 33];
    r[2..10].copy_from_slice(&both_endian_u32(lba));
    r[10..18].copy_from_slice(&both_endian_u32(len));
    r[25] = if dir { 2 } else { 0 };
    r[28..32].copy_from_slice(&[1, 0, 0, 1]); // volume sequence number 1, both-endian
    r[32] = name.len() as u8;
    r.extend(name);
    if !r.len().is_multiple_of(2) {
        r.push(0);
    }
    r[0] = r.len() as u8;
    r
}

/// An image of `blocks` logical blocks in `framing` whose primary volume descriptor names
/// `system_id` (padded with spaces) and the root directory at [`ISO_ROOT_LBA`], `root.len()` bytes
/// long, whose bytes are `root`; `files` are (block, bytes) written from that block on. A raw
/// framing gives every sector its sync, its address (BCD minutes, seconds and frames of block +
/// 150) and its mode, and a Mode 2 sector its data subheader.
pub fn iso9660_image(
    framing: Framing,
    system_id: &str,
    root: &[u8],
    files: &[(u32, &[u8])],
    blocks: u32,
) -> Vec<u8> {
    let mut pvd = vec![0u8; ISO_BLOCK];
    pvd[..7].copy_from_slice(b"\x01CD001\x01");
    let mut padded = [b' '; 32];
    padded[..system_id.len()].copy_from_slice(system_id.as_bytes());
    pvd[8..40].copy_from_slice(&padded);
    let mut volume = [b' '; 32];
    volume[..4].copy_from_slice(b"RUYA");
    pvd[40..72].copy_from_slice(&volume);
    pvd[80..88].copy_from_slice(&both_endian_u32(blocks));
    pvd[120..124].copy_from_slice(&[1, 0, 0, 1]); // volume set size 1
    pvd[124..128].copy_from_slice(&[1, 0, 0, 1]); // volume sequence number 1
    pvd[128..132].copy_from_slice(&[0x00, 0x08, 0x08, 0x00]); // logical block size 2048
    let record = iso_record(&[0], true, ISO_ROOT_LBA, root.len() as u32);
    pvd[ISO_ROOT_RECORD..ISO_ROOT_RECORD + record.len()].copy_from_slice(&record);
    pvd[881] = 1; // file structure version
    let terminator = b"\xffCD001\x01";
    let mut image = vec![0u8; blocks as usize * framing.sector()];
    if framing != Framing::Cooked {
        for lba in 0..blocks {
            let at = lba as usize * framing.sector();
            let bcd = |v: u32| (((v / 10) << 4) | (v % 10)) as u8;
            let frames = lba + 150;
            image[at..at + 12].copy_from_slice(&CD_SYNC);
            image[at + 12] = bcd(frames / 75 / 60);
            image[at + 13] = bcd(frames / 75 % 60);
            image[at + 14] = bcd(frames % 75);
            if framing == Framing::Mode1 {
                image[at + 15] = 1;
            } else {
                image[at + 15] = 2;
                image[at + 16..at + 24].copy_from_slice(&[0, 0, 0x08, 0, 0, 0, 0x08, 0]);
            }
        }
    }
    let mut put = |lba: u32, bytes: &[u8]| {
        for (n, chunk) in bytes.chunks(ISO_BLOCK).enumerate() {
            let at = framing.at(lba + n as u32, 0);
            image[at..at + chunk.len()].copy_from_slice(chunk);
        }
    };
    put(16, &pvd);
    put(17, terminator);
    put(ISO_ROOT_LBA, root);
    for (lba, bytes) in files {
        put(*lba, bytes);
    }
    image
}

/// An iso9660 image in `framing` whose root holds `.` and `..`, then `entries` (name as on the
/// disc, bytes): a name ending in `/` is a directory (the slash dropped, its extent those bytes,
/// at least one block), any other a file. The root is one block; each entry's extent starts at the
/// next free block after it.
pub fn iso9660(framing: Framing, system_id: &str, entries: &[(&str, &[u8])]) -> Vec<u8> {
    let mut root = iso_record(&[0], true, ISO_ROOT_LBA, ISO_BLOCK as u32);
    root.extend(iso_record(&[1], true, ISO_ROOT_LBA, ISO_BLOCK as u32));
    let mut next = ISO_ROOT_LBA + 1;
    let mut files = Vec::new();
    for (name, bytes) in entries {
        let (name, dir) = match name.strip_suffix('/') {
            Some(dir) => (dir, true),
            None => (*name, false),
        };
        let len = if dir {
            bytes.len().max(ISO_BLOCK)
        } else {
            bytes.len()
        };
        root.extend(iso_record(name.as_bytes(), dir, next, len as u32));
        files.push((next, *bytes));
        next += len.div_ceil(ISO_BLOCK).max(1) as u32;
    }
    assert!(root.len() <= ISO_BLOCK, "the fixture's root is one block");
    root.resize(ISO_BLOCK, 0);
    iso9660_image(framing, system_id, &root, &files, next)
}

/// A PlayStation disc's data track as a `.bin` (raw Mode 2 Form 1 sectors): the system
/// identifier `PLAYSTATION` (psx-spx, "CDROM Disk Format", ISO volume descriptors) and a
/// `SYSTEM.CNF` whose `BOOT` line names the executable (psx-spx, "CDROM File Formats", PlayStation
/// EXE and SYSTEM.CNF), a `PS-X EXE` carrying `tag`. The image's table signs it as `psx`.
pub fn ps1_disc(tag: &str) -> Vec<u8> {
    let exe = [b"PS-X EXE".as_slice(), tag.as_bytes()].concat();
    iso9660(
        Framing::Mode2Form1,
        "PLAYSTATION",
        &[
            (
                "SYSTEM.CNF;1",
                b"BOOT = cdrom:\\SLUS_000.01;1\r\nTCB = 4\r\nEVENT = 10\r\nSTACK = 801FFFF0\r\n",
            ),
            ("SLUS_000.01;1", &exe),
        ],
    )
}

/// A PlayStation 2 DVD as a `.iso` (cooked sectors): the system identifier `PLAYSTATION` and a
/// `SYSTEM.CNF` whose `BOOT2` line names the executable (PCSX2, `pcsx2/CDVD/CDVD.cpp`,
/// `GetPS2ElfName`), an ELF carrying `tag`. The image's table signs it as `ps2`.
pub fn ps2_disc(tag: &str) -> Vec<u8> {
    let elf = [b"\x7fELF".as_slice(), tag.as_bytes()].concat();
    iso9660(
        Framing::Cooked,
        "PLAYSTATION",
        &[
            (
                "SYSTEM.CNF;1",
                b"BOOT2 = cdrom0:\\SLUS_200.01;1\r\nVER = 1.00\r\nVMODE = NTSC\r\n",
            ),
            ("SLUS_200.01;1", &elf),
        ],
    )
}

/// A PSP UMD as a `.iso` (cooked sectors): the system identifier `PSP GAME` (PPSSPP,
/// `Core/Loaders.cpp`, `Identify_File`), the `PSP_GAME` directory and the `UMD_DATA.BIN` of a
/// pressed disc (the same file, `DetectUmdDiscType`: serial, id, version, `G` for a game) carrying
/// `tag`. The image's table signs it as `psp`.
pub fn psp_umd(tag: &str) -> Vec<u8> {
    let umd = [
        b"ULUS-10041|06B7CAAD47576766|0001|G|".as_slice(),
        tag.as_bytes(),
    ]
    .concat();
    iso9660(
        Framing::Cooked,
        "PSP GAME",
        &[("PSP_GAME/", b""), ("UMD_DATA.BIN;1", &umd)],
    )
}

/// A Linux live ISO in cooked sectors (ECMA-119): the system identifier `LINUX` and a root of the
/// `EFI`, `ISOLINUX` and `LIVEOS` directories and the El Torito boot catalogue. No system's
/// signature holds (ADR-048 A19 point 8).
pub fn linux_iso() -> Vec<u8> {
    iso9660(
        Framing::Cooked,
        "LINUX",
        &[
            ("EFI/", b""),
            ("ISOLINUX/", b""),
            ("LIVEOS/", b""),
            ("BOOT.CAT;1", &[0x01; 64]),
        ],
    )
}
