//! RUY-1985: the one matching rule of `requires.rom` (`RomRequirement::rank` and its pick order),
//! which the launcher's pick of a held ROM and the library's port <-> ROM link both use.

use ruya_play_format::manifest::{Localized, RomCandidate, RomDump, RomRequirement};

const A: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const B: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
const C: &str = "cccccccccccccccccccccccccccccccccccccccc";

fn entry<'a>(system: &'a str, sha1: &'a str, discs: u32, id: &'a str) -> RomCandidate<'a> {
    RomCandidate {
        system,
        sha1,
        discs,
        id,
    }
}

fn need() -> RomRequirement {
    labelled([None, None])
}

/// [`need`] with a label for each of its two dumps.
fn labelled(labels: [Option<&str>; 2]) -> RomRequirement {
    let dump = |sha1: &str, label: Option<&str>| RomDump {
        sha1: sha1.into(),
        label: label.map(str::to_owned),
        size: None,
    };
    RomRequirement {
        system: "chip8".into(),
        name: Localized::from([("en".to_string(), "Pong".to_string())]),
        dumps: vec![dump(A, labels[0]), dump(B, labels[1])],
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
fn the_pick_order_is_the_rank_then_the_most_discs_then_the_lowest_id() {
    let n = need();
    let entries = [
        entry("chip8", B, 4, "1"), // rank 1, whatever its discs
        entry("chip8", C, 9, "2"), // not listed
        entry("chip8", A, 1, "9"), // rank 0, one disc, higher id
        entry("nes", A, 9, "0"),   // another system
        entry("chip8", A, 1, "3"), // rank 0, one disc, lower id
        entry("chip8", B, 1, "0"), // rank 1, one disc, lowest id
        entry("chip8", A, 2, "8"), // rank 0, two discs
        entry("chip8", A, 3, "7"), // rank 0, three discs
        entry("chip8", A, 2, "5"), // rank 0, two discs, lower id
    ];
    assert_eq!(n.pick_order(entries), vec![7, 8, 6, 4, 2, 0, 5]);
    assert!(n.pick_order([entry("chip8", C, 1, "1")]).is_empty());
    assert!(n.pick_order(std::iter::empty()).is_empty());
}

/// ADR-039 amendment 3: a label is display only. Whatever the dumps are called (another dump's
/// SHA-1 included), the match, the order and the SHA-1s of the door's request are the same.
#[test]
fn a_label_never_changes_what_matches_or_the_order() {
    let entries = [
        entry("chip8", B, 1, "1"),
        entry("chip8", C, 1, "0"),
        entry("chip8", A, 1, "9"),
    ];
    for labels in [
        [None, None],
        [Some("USA"), Some("Europe")],
        [None, Some("0 first")],
        [Some(C), Some(A)],
    ] {
        let n = labelled(labels);
        assert_eq!(n.pick_order(entries), vec![2, 0], "{labels:?}");
        assert_eq!(n.rank("chip8", C), None, "{labels:?}");
        assert_eq!(n.sha1s(), [A, B], "{labels:?}");
    }
}
