//! `ruya-gamedata` reads the helper's table and reply through this crate and must not link the
//! helper's HTTPS stack (RUY-1423, from the RUY-1417 review): this crate's whole dependency tree,
//! as `Cargo.lock` records it, holds no HTTP or TLS crate. The helper's own tree does (the
//! check would hold nothing if it could not see them).

use ruya_lock_walk::lock_tree;
use std::path::Path;

/// The network crates the helper pulls in (ADR-048 A14.6).
const HTTP_STACK: [&str; 5] = ["ureq", "ureq-proto", "rustls", "rustls-webpki", "ring"];

#[test]
fn the_wire_links_no_http_or_tls_crate() {
    let workspace = Path::new(env!("CARGO_MANIFEST_DIR")).join("..");
    let wire = lock_tree(&workspace, "ruya-romfetch-wire");
    assert!(
        wire.contains("ruya-seqpacket"),
        "the walk reaches the dependencies: {wire:?}"
    );
    for name in HTTP_STACK {
        assert!(!wire.contains(name), "ruya-romfetch-wire pulls in {name}");
    }
    let helper = lock_tree(&workspace, "ruya-romfetch");
    for name in HTTP_STACK {
        assert!(helper.contains(name), "the helper's tree lacks {name}");
    }
}
