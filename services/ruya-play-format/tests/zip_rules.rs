//! `ZipRules` (RUY-1309): the ROM import helper reads zips with `ZipSource` under its own entry
//! cap and counts expansion on what it writes, not on the declared sizes; a package keeps both
//! of its rules (`ZipSource::new`).

mod common;

use common::*;
use ruya_play_format::{ZipRules, ZipSource};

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
    };
    assert_eq!(open(rom), Ok(()));
    let fewer = ZipRules {
        max_entries: z.len() - 1,
        ..rom
    };
    assert_eq!(open(fewer), Err(vec!["zip.too_many_entries".to_string()]));
}
