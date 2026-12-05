//! `ruya-gamedata` reads the import helper's wire through this crate and must not link the
//! helper's archive crates or hashers (RUY-1475, from the RUY-1384 review): this crate's whole
//! dependency tree, as `Cargo.lock` records it, holds none of them. The helper's own tree does
//! (the check would hold nothing if it could not see them).

use ruya_lock_walk::lock_tree;
use std::path::Path;

/// What the helper pulls in to unpack and hash.
const ARCHIVE_STACK: [&str; 6] = [
    "sevenz-rust2",
    "lzma-rust2",
    "ruya-play-format",
    "sha1",
    "md-5",
    "crc32fast",
];

#[test]
fn the_wire_links_no_archive_crate_or_hasher() {
    let workspace = Path::new(env!("CARGO_MANIFEST_DIR")).join("..");
    let wire = lock_tree(&workspace, "ruya-romimport-wire");
    assert!(
        wire.contains("ruya-seqpacket"),
        "the walk reaches the dependencies: {wire:?}"
    );
    for name in ARCHIVE_STACK {
        assert!(!wire.contains(name), "ruya-romimport-wire pulls in {name}");
    }
    let helper = lock_tree(&workspace, "ruya-romimport");
    for name in ARCHIVE_STACK {
        assert!(helper.contains(name), "the helper's tree lacks {name}");
    }
}
