//! Whether a Windows program is a 32-bit one, from its header: `validate` warns when such a program
//! starts without `permissions.multiarch`, because the console's sandbox then kills it (05 section
//! 6.3). The bytes are untrusted: every read is checked, and what is no PE file is no 32-bit
//! program.

/// How much of a program [`is_32_bit`] needs to see. The headers of a real program and the CLR
/// header of a .NET one are in the first kilobytes.
pub const HEAD_BYTES: u64 = 64 * 1024;

const MACHINE_I386: u16 = 0x014c;
const MAGIC_PE32: u16 = 0x010b;
/// The data directory of the CLR header.
const DIR_CLR: usize = 14;
const CLR_IL_ONLY: u32 = 0x1;
const CLR_32_BIT_REQUIRED: u32 = 0x2;

fn u16_at(b: &[u8], at: usize) -> Option<u16> {
    let s = b.get(at..at.checked_add(2)?)?;
    Some(u16::from_le_bytes(s.try_into().ok()?))
}

fn u32_at(b: &[u8], at: usize) -> Option<u32> {
    let s = b.get(at..at.checked_add(4)?)?;
    Some(u32::from_le_bytes(s.try_into().ok()?))
}

/// Whether the program that starts with `head` (its first [`HEAD_BYTES`]) runs as a 32-bit
/// process: a PE32 file for i386. A .NET program built for any processor has that header too, but
/// Windows and Wine run it as a 64-bit process, so it is none, except in a 32-bit prefix (`win32`),
/// where nothing else can run.
pub fn is_32_bit(head: &[u8], win32: bool) -> bool {
    pe32_i386(head).is_some_and(|pe| win32 || !clr_flags(head, pe).is_some_and(any_cpu))
}

fn any_cpu(clr_flags: u32) -> bool {
    clr_flags & CLR_IL_ONLY != 0 && clr_flags & CLR_32_BIT_REQUIRED == 0
}

/// Where the PE header of a PE32 i386 file starts; `None` for any other file.
fn pe32_i386(b: &[u8]) -> Option<usize> {
    if !b.starts_with(b"MZ") {
        return None;
    }
    let pe = u32_at(b, 0x3c)? as usize;
    let found = b.get(pe..pe.checked_add(4)?)? == b"PE\0\0"
        && u16_at(b, pe + 4)? == MACHINE_I386
        && u16_at(b, pe + 24)? == MAGIC_PE32;
    found.then_some(pe)
}

/// The flags of the CLR header of the PE32 file whose PE header is at `pe`; `None` when it is no
/// .NET program or the header is not in `b`.
fn clr_flags(b: &[u8], pe: usize) -> Option<u32> {
    let optional = pe + 24;
    if u32_at(b, optional + 92)? as usize <= DIR_CLR {
        return None;
    }
    let rva = u32_at(b, optional + 96 + DIR_CLR * 8)?;
    if rva == 0 {
        return None;
    }
    let sections = optional + usize::from(u16_at(b, pe + 20)?);
    for i in 0..usize::from(u16_at(b, pe + 6)?) {
        let section = sections + i * 40;
        let (address, size) = (u32_at(b, section + 12)?, u32_at(b, section + 16)?);
        if let Some(inside) = rva.checked_sub(address).filter(|o| *o < size) {
            let file = (u32_at(b, section + 20)? as usize).checked_add(inside as usize)?;
            return u32_at(b, file.checked_add(16)?);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The headers of a program: `machine` and `magic`, and a CLR header with `clr` flags.
    fn program(machine: u16, magic: u16, clr: Option<u32>) -> Vec<u8> {
        let mut b = vec![0u8; 0x240];
        let mut put = |at: usize, v: &[u8]| b[at..at + v.len()].copy_from_slice(v);
        put(0, b"MZ");
        put(0x3c, &0x80u32.to_le_bytes());
        put(0x80, b"PE\0\0");
        put(0x84, &machine.to_le_bytes());
        put(0x86, &1u16.to_le_bytes()); // sections
        put(0x94, &224u16.to_le_bytes()); // size of the optional header
        put(0x98, &magic.to_le_bytes());
        put(0x98 + 92, &16u32.to_le_bytes()); // data directories
        let section = 0x98 + 224;
        put(section + 12, &0x2000u32.to_le_bytes());
        put(section + 16, &0x40u32.to_le_bytes());
        put(section + 20, &0x200u32.to_le_bytes());
        if let Some(flags) = clr {
            put(0x98 + 96 + 14 * 8, &0x2008u32.to_le_bytes());
            put(0x208 + 16, &flags.to_le_bytes());
        }
        b
    }

    #[test]
    fn the_machine_decides() {
        assert!(is_32_bit(&program(0x014c, 0x010b, None), false));
        assert!(!is_32_bit(&program(0x8664, 0x020b, None), false), "x86_64");
        assert!(!is_32_bit(&program(0xaa64, 0x020b, None), false), "arm64");
        assert!(
            !is_32_bit(&program(0x014c, 0x020b, None), false),
            "no such file"
        );
        assert!(
            !is_32_bit(&program(0x01c4, 0x010b, None), false),
            "32-bit ARM"
        );
        for other in [&b""[..], b"MZ", b"#!/bin/sh\n", b"\x7fELF"] {
            assert!(!is_32_bit(other, false), "{other:?}");
        }
        let mut no_mz = program(0x014c, 0x010b, None);
        no_mz[0] = b'N';
        assert!(!is_32_bit(&no_mz, false));
        let mut no_pe = program(0x014c, 0x010b, None);
        no_pe[0x80] = b'N';
        assert!(!is_32_bit(&no_pe, false), "an MS-DOS program");
    }

    #[test]
    fn a_net_program_is_32_bit_only_when_it_says_so() {
        let net = |flags| is_32_bit(&program(0x014c, 0x010b, Some(flags)), false);
        assert!(!net(0x1), "any processor");
        assert!(!net(0x9), "any processor, signed");
        assert!(net(0x3), "x86");
        assert!(net(0x2_0003), "any processor, 32-bit preferred");
        assert!(net(0x0), "with native i386 code in it");
    }

    #[test]
    fn a_32_bit_prefix_runs_every_i386_program_as_32_bit() {
        let any = program(0x014c, 0x010b, Some(0x1));
        assert!(is_32_bit(&any, true), "any processor");
        assert!(is_32_bit(&program(0x014c, 0x010b, None), true));
        assert!(!is_32_bit(&program(0x8664, 0x020b, None), true), "x86_64");
    }

    #[test]
    fn a_cut_off_or_lying_header_is_read_within_bounds() {
        let whole = program(0x014c, 0x010b, Some(0x1));
        for n in 0..whole.len() {
            // Up to the magic it is no program yet; the rest never panics.
            let said = is_32_bit(&whole[..n], false);
            assert!(!said || n >= 0x9a, "{n}");
        }
        for at in [
            0x3c,
            0x98 + 92,
            0x98 + 96 + 14 * 8,
            0x98 + 224 + 12,
            0x98 + 224 + 20,
        ] {
            let mut b = whole.clone();
            b[at..at + 4].fill(0xff);
            is_32_bit(&b, false);
        }
        let mut sections = whole.clone();
        sections[0x86..0x88].fill(0xff);
        sections[0x98 + 224 + 12] = 0xff;
        is_32_bit(&sections, false);
    }
}
