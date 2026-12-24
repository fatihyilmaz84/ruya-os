//! The permission table against the sandbox floor (ADR-048 A15 amendment (b), architect's ruling of
//! 2026-12-05; RUY-1482): a `.play` app's metadata is built from `PERMISSIONS` only, so no value of
//! the vocabulary may grant what `ruya_flatpak::escape` would negate, the global's tokens included
//! (amendment (i)).

use ruya_flatpak::escape::{floor, nested_grants};
use ruya_play_trust::metadata_sections;
use ruya_play_trust::permissions::{Section, PERMISSIONS};

#[test]
fn every_grant_of_the_table_passes_the_floor_unnegated() {
    let mut files = 0;
    for permission in PERMISSIONS {
        for grant in permission.grants {
            // The grant as the generated metadata writes it, whichever section it is in.
            let keyfile = metadata_sections(&[*grant]);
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
    // All of them in one app: no folder is asked together with something below it (amendment (o)
    // point 6, which the Store refuses).
    let all: Vec<_> = PERMISSIONS
        .iter()
        .flat_map(|p| p.grants.iter().copied())
        .collect();
    assert_eq!(nested_grants(&metadata_sections(&all)).unwrap(), None);
    // Control: removable_media read and write, `/run/media:ro` and `/run/media`.
    assert_eq!(files, 2);
}
