//! `ZipRules` (RUY-1309): the ROM import helper reads zips with `ZipSource` under its own entry
//! cap and counts expansion on what it writes, not on the declared sizes; a package keeps both
//! of its rules (`ZipSource::new`).

mod common;

use common::*;
use ruya_play_format::{Source, ZipRules, ZipSource};

#[test]
fn zip_rules_set_the_entry_cap_and_the_declared_ratio() {
    let mut fx = Fx::minimal();
    fx.file("payload/bomb.bin", &vec![0u8; 8 * 1024 * 1024]);
    let mut z = fx.zip_entries();
    z.iter_mut()
        .find(|e| e.name == "payload/bomb.bin")
        .expect("the bomb")
        .method = 8;
    let bytes = write_zip(&z);
    let open = |rules: ZipRules| {
        ZipSource::with_rules(std::io::Cursor::new(bytes.clone()), rules)
            .map(|_| ())
            .map_err(|p| p.iter().map(|p| p.code.clone()).collect::<Vec<_>>())
    };
    assert_eq!(open(ZipRules::PACKAGE), Err(vec!["zip.ratio".to_string()]));
    assert_eq!(
        ZipSource::new(std::io::Cursor::new(bytes.clone()))
            .map(|_| ())
            .map_err(|p| p[0].code.clone()),
        Err("zip.ratio".to_string()),
        "new() is the package's rules"
    );
    let rom = ZipRules {
        max_entries: z.len(),
        declared_ratio: false,
        ..ZipRules::PACKAGE
    };
    assert_eq!(open(rom), Ok(()));
    let fewer = ZipRules {
        max_entries: z.len() - 1,
        ..rom
    };
    assert_eq!(open(fewer), Err(vec!["zip.too_many_entries".to_string()]));
}

/// The rules a ROM zip needs (RUY-1868), each on alone: a package refuses each shape, the rule
/// accepts exactly it.
#[test]
fn each_rom_rule_accepts_its_own_shape_only() {
    let open = |bytes: &[u8], rules: ZipRules| {
        ZipSource::with_rules(std::io::Cursor::new(bytes.to_vec()), rules)
            .map(|z| {
                let mut n: Vec<String> = z.entries().unwrap().into_iter().map(|e| e.path).collect();
                n.sort();
                n
            })
            .map_err(|p| p[0].code.clone())
    };
    let base = ZipRules {
        max_entries: 16,
        declared_ratio: false,
        ..ZipRules::PACKAGE
    };

    // An archive comment: up to `comment_max`, nothing after it.
    let mut commented = write_zip(&[ZE::file("a.bin", b"abc".to_vec())]);
    let n = commented.len();
    commented[n - 2..].copy_from_slice(&5u16.to_le_bytes());
    commented.extend(b"hello");
    let trailing = Err("zip.trailing_data".to_string());
    assert_eq!(open(&commented, base), trailing);
    let comments = ZipRules {
        comment_max: 5,
        ..base
    };
    assert_eq!(open(&commented, comments), Ok(vec!["a.bin".to_string()]));
    assert_eq!(
        open(
            &commented,
            ZipRules {
                comment_max: 4,
                ..base
            }
        ),
        trailing
    );
    let mut after = commented.clone();
    after.push(b'!');
    assert_eq!(open(&after, comments), trailing);
    // A comment that holds a zip record, or a second end record ending the file, is refused.
    let with_comment = |comment: &[u8]| {
        let mut z = write_zip(&[ZE::file("a.bin", b"abc".to_vec())]);
        let n = z.len();
        z[n - 2..].copy_from_slice(&(comment.len() as u16).to_le_bytes());
        z.extend(comment);
        z
    };
    let wide = ZipRules {
        comment_max: 64,
        ..base
    };
    for record in [b"PK\x05\x06", b"PK\x06\x06", b"PK\x06\x07"] {
        let comment = [b"see ".as_slice(), record, b" here"].concat();
        assert_eq!(
            open(&with_comment(&comment), wide),
            Err("zip.malformed".to_string()),
            "{comment:?}"
        );
    }
    let mut second = b"PK\x05\x06".to_vec();
    second.extend([0u8; 16]);
    second.extend(2u16.to_le_bytes());
    second.extend(b"zz");
    let two = ZipSource::with_rules(std::io::Cursor::new(with_comment(&second)), wide)
        .map(|_| ())
        .map_err(|p| p[0].message.clone());
    assert!(
        two.as_ref().is_err_and(|m| m.contains("two end records")),
        "{two:?}"
    );

    // A name that is not UTF-8 and has no UTF-8 flag is CP437; with the flag it is refused.
    let mut cp437 = ZE::file("x", b"abc".to_vec());
    cp437.name_bytes = Some(b"Pok\x82mon.bin".to_vec());
    let legacy = ZipRules {
        legacy_names: true,
        ..base
    };
    let bytes = write_zip(std::slice::from_ref(&cp437));
    assert_eq!(open(&bytes, base), Err("path.invalid_utf8".to_string()));
    assert_eq!(
        open(&bytes, legacy),
        Ok(vec!["Pok\u{e9}mon.bin".to_string()])
    );
    cp437.flags = 0x800;
    let flagged = write_zip(&[cp437]);
    assert_eq!(open(&flagged, legacy), Err("path.invalid_utf8".to_string()));

    // A folder entry stored as an empty deflate stream.
    let dir = write_zip(&[
        ZE::dir("d").deflated(),
        ZE::file("d/a.bin", b"abc".to_vec()),
    ]);
    assert_eq!(open(&dir, base), Err("zip.malformed".to_string()));
    let dirs = ZipRules {
        deflated_dirs: true,
        ..base
    };
    assert_eq!(
        open(&dir, dirs),
        Ok(vec!["d".to_string(), "d/a.bin".to_string()])
    );
    // More packed bytes than an empty stream needs, or a size, is content.
    let mut big = ZE::dir("d").deflated();
    big.precompressed = Some(vec![0u8; 17]);
    assert_eq!(
        open(&write_zip(&[big]), dirs),
        Err("zip.malformed".to_string())
    );
}
