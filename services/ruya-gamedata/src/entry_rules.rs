//! The shape rules of one entry's members, held once (RUY-1532). The index (`index.rs`, an entry
//! read from the file) and the mover (`mover.rs`, an entry about to be written) both ask whether
//! a set of members is a thing the collection may hold: 1 to `MAX_ENTRY_MEMBERS` of them, in the
//! order OpenRom serves (ADR-048 A11 point 7), with a disc count they can hold
//! (`ruya_ids::check_disc_count`, RUY-1591), each with a plain file name and a sha1, no name
//! twice. Each caller maps a [`EntryFault`] to its own answer: the index to the sentence in its
//! left-out list, the mover to a [`crate::mover::Problem`]. What only one side knows (the index's
//! title, region and system; the mover's staged files) stays with that side.

use ruya_ids::{DiscCountError, MemberOrderError};

/// One member as the rules see it: its file name and its sha1.
pub type MemberRef<'a> = (&'a str, &'a str);

/// Why a set of members is no entry. A member is named by its index in the slice.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EntryFault {
    /// This many members, not 1 to `MAX_ENTRY_MEMBERS`.
    Count(usize),
    /// The primary and the descriptor are in the wrong places.
    Order(MemberOrderError),
    /// The disc count does not fit the members.
    Discs(DiscCountError),
    /// The member's name is no plain file name (`ruya_fs::valid_file_name`).
    NotFileName(usize),
    /// The member's name carries a control or a direction-override character.
    NotPlainText(usize),
    /// The member's name is the name of an earlier member.
    NameTwice(usize),
    /// The member's sha1 is not 40 lowercase hex digits.
    BadSha1(usize),
}

/// The count, the order and the disc count of `members`, the first rules (before anything about
/// one member).
pub fn check_shape(
    members: &[MemberRef<'_>],
    primary: usize,
    discs: usize,
) -> Result<(), EntryFault> {
    let Some(&(first, _)) = members.first() else {
        return Err(EntryFault::Count(0));
    };
    if members.len() > ruya_ids::MAX_ENTRY_MEMBERS {
        return Err(EntryFault::Count(members.len()));
    }
    ruya_ids::check_member_order(first, members.len(), primary).map_err(EntryFault::Order)?;
    ruya_ids::check_disc_count(first, members.len(), discs).map_err(EntryFault::Discs)
}

/// What each member must be, in member order: a plain file name, its name once, a sha1.
pub fn check_members(members: &[MemberRef<'_>]) -> Result<(), EntryFault> {
    for (at, &(name, sha1)) in members.iter().enumerate() {
        if !ruya_fs::valid_file_name(name) {
            return Err(EntryFault::NotFileName(at));
        }
        if !ruya_ids::plain_text(name) {
            return Err(EntryFault::NotPlainText(at));
        }
        if members[..at].iter().any(|&(known, _)| known == name) {
            return Err(EntryFault::NameTwice(at));
        }
        if !ruya_ids::valid_sha1(sha1) {
            return Err(EntryFault::BadSha1(at));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const SHA: &str = "0123456789abcdef0123456789abcdef01234567";

    fn one(name: &'static str) -> Vec<MemberRef<'static>> {
        vec![(name, SHA)]
    }

    #[test]
    fn a_single_file_passes_both_rules() {
        let m = one("a.nes");
        assert_eq!(check_shape(&m, 0, 1), Ok(()));
        assert_eq!(check_members(&m), Ok(()));
    }

    #[test]
    fn no_member_and_too_many_are_a_count_fault() {
        assert_eq!(check_shape(&[], 0, 1), Err(EntryFault::Count(0)));
        let names: Vec<String> = (0..=ruya_ids::MAX_ENTRY_MEMBERS)
            .map(|i| format!("m{i}.bin"))
            .collect();
        let many: Vec<MemberRef<'_>> = names.iter().map(|n| (n.as_str(), SHA)).collect();
        assert_eq!(
            check_shape(&many, 1, 1),
            Err(EntryFault::Count(ruya_ids::MAX_ENTRY_MEMBERS + 1))
        );
        // The cap itself is not a count fault (the order rule decides from there).
        assert!(!matches!(
            check_shape(&many[..ruya_ids::MAX_ENTRY_MEMBERS], 1, 1),
            Err(EntryFault::Count(_))
        ));
    }

    #[test]
    fn the_order_rule_is_the_one_in_ruya_ids() {
        let m = one("a.nes");
        assert_eq!(
            check_shape(&m, 1, 1),
            Err(EntryFault::Order(MemberOrderError::PrimaryNamesNoMember(1)))
        );
        let set: Vec<MemberRef<'_>> = vec![("a.bin", SHA), ("b.bin", SHA)];
        assert_eq!(
            check_shape(&set, 1, 1),
            Err(EntryFault::Order(MemberOrderError::FirstIsNoDescriptor))
        );
        let set: Vec<MemberRef<'_>> = vec![("a.cue", SHA), ("b.bin", SHA)];
        assert_eq!(
            check_shape(&set, 0, 1),
            Err(EntryFault::Order(MemberOrderError::PrimaryIsDescriptor))
        );
        assert_eq!(check_shape(&set, 1, 1), Ok(()));
    }

    #[test]
    fn the_disc_rule_is_the_one_in_ruya_ids() {
        let m3u: Vec<MemberRef<'_>> = vec![("g.m3u", SHA), ("d1.chd", SHA), ("d2.chd", SHA)];
        assert_eq!(check_shape(&m3u, 1, 2), Ok(()));
        assert_eq!(
            check_shape(&m3u, 1, 0),
            Err(EntryFault::Discs(DiscCountError::OutOfRange(0)))
        );
        let cue: Vec<MemberRef<'_>> = vec![("g.cue", SHA), ("g.bin", SHA)];
        assert_eq!(
            check_shape(&cue, 1, 2),
            Err(EntryFault::Discs(DiscCountError::ManyWithoutM3u(2)))
        );
        // The order rule answers first.
        assert_eq!(
            check_shape(&cue, 0, 0),
            Err(EntryFault::Order(MemberOrderError::PrimaryIsDescriptor))
        );
    }

    #[test]
    fn a_name_that_is_no_file_name_names_its_member() {
        for bad in ["", ".hidden", "a/b", "a\\b", "tab\tname"] {
            let m: Vec<MemberRef<'_>> = vec![("ok.nes", SHA), (bad, SHA)];
            assert_eq!(
                check_members(&m),
                Err(EntryFault::NotFileName(1)),
                "{bad:?}"
            );
        }
    }

    #[test]
    fn a_direction_override_in_a_name_is_not_plain_text() {
        // A valid file name for the file system (valid_file_name lets it through), not plain text.
        let name = "a\u{202e}gpj.nes";
        assert!(ruya_fs::valid_file_name(name));
        assert_eq!(
            check_members(&[(name, SHA)]),
            Err(EntryFault::NotPlainText(0))
        );
    }

    #[test]
    fn a_name_twice_names_the_second_member() {
        let m: Vec<MemberRef<'_>> = vec![("a.cue", SHA), ("b.bin", SHA), ("b.bin", SHA)];
        assert_eq!(check_members(&m), Err(EntryFault::NameTwice(2)));
    }

    #[test]
    fn a_sha1_that_is_not_40_lowercase_hex_digits_names_its_member() {
        for bad in ["", "ABCDEF0123456789abcdef0123456789abcdef01", "0123"] {
            let m: Vec<MemberRef<'_>> = vec![("a.nes", SHA), ("b.nes", bad)];
            assert_eq!(check_members(&m), Err(EntryFault::BadSha1(1)), "{bad:?}");
        }
    }

    #[test]
    fn the_name_rules_run_before_the_name_twice_and_the_sha1() {
        // One member with every fault: the first rule in the order above answers.
        assert_eq!(
            check_members(&[("a/b", "no")]),
            Err(EntryFault::NotFileName(0))
        );
        assert_eq!(
            check_members(&[("a.nes", SHA), ("a.nes", "no")]),
            Err(EntryFault::NameTwice(1))
        );
    }
}
