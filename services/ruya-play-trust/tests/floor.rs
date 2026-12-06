//! The permission table against the sandbox floor (ADR-048 A15 amendment (b), architect's ruling of
//! 2026-12-05; RUY-1482): a `.play` app's metadata is built from `PERMISSIONS` only, so no value of
//! the vocabulary may grant what `ruya_flatpak::escape` would negate, the global's tokens included
//! (amendment (i)).

use ruya_flatpak::escape::floor;
use ruya_play_trust::permissions::{Section, PERMISSIONS};

#[test]
fn every_grant_of_the_table_passes_the_floor_unnegated() {
    let mut files = 0;
    for permission in PERMISSIONS {
        for grant in permission.grants {
            let keyfile = match grant.section {
                Section::Context => format!("[Context]\n{}={};\n", grant.key, grant.value),
                Section::SessionBusPolicy => {
                    format!("[Session Bus Policy]\n{}={}\n", grant.key, grant.value)
                }
            };
            assert_eq!(
                floor(&keyfile).unwrap(),
                Vec::<String>::new(),
                "{}={}: {}",
                permission.key,
                permission.value,
                grant.text()
            );
            if grant.section == Section::Context && grant.key == "filesystems" {
                files += 1;
            }
        }
    }
    // Control: removable_media read and write, `/run/media:ro` and `/run/media`.
    assert_eq!(files, 2);
}
