//! RUY-1985: the one matching rule of `requires.rom` (`RomRequirement::rank` and its pick order),
//! which the launcher's pick of a held ROM and the library's port <-> ROM link both use.

use ruya_play_format::manifest::{Localized, RomRequirement};

const A: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const B: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
const C: &str = "cccccccccccccccccccccccccccccccccccccccc";

fn need() -> RomRequirement {
    RomRequirement {
        system: "chip8".into(),
        sha1: vec![A.into(), B.into()],
        name: Localized::from([("en".to_string(), "Pong".to_string())]),
        size: None,
    }
}

#[test]
fn rank_is_the_place_of_the_sha1_in_the_packages_list() {
    let n = need();
    assert_eq!(n.rank("chip8", A), Some(0));
    assert_eq!(n.rank("chip8", B), Some(1));
}

#[test]
fn another_system_never_matches_even_with_a_listed_sha1() {
    let n = need();
    assert_eq!(n.rank("nes", A), None);
    assert_eq!(n.rank("", A), None);
    assert_eq!(n.rank("Chip8", A), None, "system ids are compared exactly");
}

#[test]
fn a_sha1_the_list_does_not_name_never_matches() {
    let n = need();
    assert_eq!(n.rank("chip8", C), None);
    assert_eq!(n.rank("chip8", ""), None);
    assert_eq!(
        n.rank("chip8", &A.to_uppercase()),
        None,
        "the collection keys lowercase hex, as the format does"
    );
}

#[test]
fn the_pick_order_is_the_rank_then_the_lowest_id_and_leaves_the_rest_out() {
    let n = need();
    let entries = [
        ("chip8", B, "1"), // rank 1
        ("chip8", C, "2"), // not listed
        ("chip8", A, "9"), // rank 0, higher id
        ("nes", A, "0"),   // another system
        ("chip8", A, "3"), // rank 0, lower id
        ("chip8", B, "0"), // rank 1, lowest id
    ];
    assert_eq!(n.pick_order(entries), vec![4, 2, 5, 0]);
    assert!(n.pick_order([("chip8", C, "1")]).is_empty());
    assert!(n.pick_order(std::iter::empty()).is_empty());
}
