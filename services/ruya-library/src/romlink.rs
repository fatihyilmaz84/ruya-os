//! The link between the `.play` ports that need the player's ROM (`requires.rom`, ADR-039
//! amendment) and the ROM collection's entries (ADR-048 point 7), both ways (RUY-1985): a port's
//! `play_rom_matches` and an entry's `rom_ports`. Pure.
//!
//! The one matching rule is the format's ([`RomRequirement::rank`] and its pick order), the rule
//! the launcher picks a held ROM by: an entry of the package's system whose primary SHA-1 is one of
//! the package's, the earliest SHA-1 of its list first, then the most discs, then the lowest id.
//! ROM items are console-wide, so the link is the same in every profile's view (a guest's too): consent stays per
//! profile at the ROM door, and nothing of it is here.
//!
//! Cost: one pass over the entries to index them by SHA-1, then per port only the entries of its
//! own SHA-1s (at most 16): no call, no file, no spawn.
//!
//! `matches` answers the same for a requirement alone (Library1 `MatchRom`, RUY-2009): a package that
//! is not installed is no item.
//!
//! A match also carries the label the package gives its dump (ADR-039 amendment 3), read by the
//! rank the match has already: package text for the port's own page, never part of the matching.

use std::collections::{BTreeMap, HashMap};

use ruya_play_format::limits::MAX_ROM_DUMPS;
use ruya_play_format::manifest::{Localized, RomCandidate, RomDump, RomRequirement};

use crate::catalog::{clip, Item};

/// An entry as the pick order takes it, with its index in `roms`.
type Entry<'a> = (usize, RomCandidate<'a>);

/// One match of a port: the entry's index in `roms` and the label of the dump it is.
type Match = (usize, Option<String>);

/// The label `need` gives the dump that `entry` is, cleaned like every outside text.
fn label(need: &RomRequirement, entry: &Entry) -> Option<String> {
    let (_, rom) = entry;
    let dump = &need.dumps[need.rank(rom.system, rom.sha1)?];
    clip(dump.label.as_deref()?)
}

/// The entries of a collection by their primary SHA-1.
struct BySha1<'a>(HashMap<&'a str, Vec<Entry<'a>>>);

impl<'a> BySha1<'a> {
    /// `roms`; an entry without a valid primary SHA-1 is not in it.
    fn new(roms: &'a [Item]) -> Self {
        let mut by_sha1: HashMap<&str, Vec<Entry>> = HashMap::new();
        for (n, item) in roms.iter().enumerate() {
            if let Some(rom) = &item.rom {
                if let Some(sha1) = rom.sha1.as_deref() {
                    let candidate = RomCandidate {
                        system: &rom.system,
                        sha1,
                        discs: rom.discs,
                        id: &item.id,
                    };
                    by_sha1.entry(sha1).or_default().push((n, candidate));
                }
            }
        }
        BySha1(by_sha1)
    }

    /// The entries `need` can use, in the pick order.
    fn matches(&self, need: &RomRequirement) -> Vec<Entry<'a>> {
        let candidates: Vec<Entry> = need
            .dumps
            .iter()
            .filter_map(|d| self.0.get(d.sha1.as_str()))
            .flatten()
            .copied()
            .collect();
        let order = need.pick_order(candidates.iter().map(|(_, key)| *key));
        order.into_iter().map(|i| candidates[i]).collect()
    }
}

/// The requirement of a package that is not installed, by its system and its dumps' SHA-1s in their
/// order: what decides the match, and no more. `None` when a `play.json` could not say it: another
/// system id grammar, no dump, too many, a malformed SHA-1 or one named twice.
pub fn requirement(system: &str, sha1s: &[String]) -> Option<RomRequirement> {
    let good =
        |(n, sha1): (usize, &String)| ruya_ids::valid_sha1(sha1) && !sha1s[..n].contains(sha1);
    let valid = ruya_ids::valid_system_id(system)
        && (1..=MAX_ROM_DUMPS).contains(&sha1s.len())
        && sha1s.iter().enumerate().all(good);
    let dump = |sha1: &String| RomDump {
        sha1: sha1.clone(),
        label: None,
        size: None,
    };
    valid.then(|| RomRequirement {
        system: system.to_owned(),
        name: Localized::new(),
        dumps: sha1s.iter().map(dump).collect(),
    })
}

/// The ids of the entries among `roms` that `need` can use, in the pick order.
pub fn matches(need: &RomRequirement, roms: &[Item]) -> Vec<String> {
    let found = BySha1::new(roms).matches(need);
    found.into_iter().map(|(n, _)| roms[n].id.clone()).collect()
}

/// Links the ports among `flatpak` with the entries among `roms`: every earlier link is replaced.
/// A port's matches are in the pick order; an entry's ports in the order of `flatpak` (the Flatpak
/// list's: title, then id). An entry without a valid primary SHA-1 matches nothing.
pub fn link(flatpak: &mut [Item], roms: &mut [Item]) {
    let found: Vec<(usize, Vec<Match>)> = {
        let by_sha1 = BySha1::new(roms);
        flatpak
            .iter()
            .enumerate()
            .filter_map(|(p, item)| {
                let need = &item.play.as_ref()?.requires_rom.as_ref()?.need;
                let matches = by_sha1.matches(need);
                let labelled = matches.iter().map(|entry| (entry.0, label(need, entry)));
                Some((p, labelled.collect()))
            })
            .collect()
    };
    for item in roms.iter_mut() {
        if let Some(rom) = item.rom.as_mut() {
            rom.ports.clear();
        }
    }
    for (p, entries) in found {
        let port = flatpak[p].id.clone();
        let mut matches = Vec::with_capacity(entries.len());
        let mut match_labels = BTreeMap::new();
        for (n, label) in entries {
            matches.push(roms[n].id.clone());
            if let Some(label) = label {
                match_labels.insert(roms[n].id.clone(), label);
            }
            if let Some(rom) = roms[n].rom.as_mut() {
                rom.ports.push(port.clone());
            }
        }
        if let Some(needs) = flatpak[p]
            .play
            .as_mut()
            .and_then(|play| play.requires_rom.as_mut())
        {
            needs.matches = Some(matches);
            needs.match_labels = match_labels;
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::catalog::{Kind, Source};
    use crate::play::{PlayInfo, PlayRom};
    use crate::roms::RomInfo;

    pub(crate) const A: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    pub(crate) const B: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
    const C: &str = "cccccccccccccccccccccccccccccccccccccccc";

    pub(crate) fn port(id: &str, sha1s: &[&str]) -> Item {
        let dumps: Vec<_> = sha1s.iter().map(|s| (*s, None)).collect();
        labelled(id, &dumps)
    }

    /// A port with the label of each dump.
    pub(crate) fn labelled(id: &str, dumps: &[(&str, Option<&str>)]) -> Item {
        let need = RomRequirement {
            system: "megadrive".into(),
            name: Localized::from([("en".to_string(), "Lanternfall".to_string())]),
            dumps: dumps
                .iter()
                .map(|(sha1, label)| RomDump {
                    sha1: sha1.to_string(),
                    label: label.map(str::to_owned),
                    size: Some(1_048_576),
                })
                .collect(),
        };
        Item {
            id: format!("flatpak:play.{id}"),
            kind: Kind::Game,
            title: id.into(),
            source: Source::Flatpak,
            launch: format!("flatpak:play.{id}"),
            art: Vec::new(),
            last_played: 0,
            added: 0,
            play: Some(PlayInfo {
                requires_rom: Some(PlayRom::new(need, None)),
                ..PlayInfo::default()
            }),
            declared: Vec::new(),
            rom: None,
            systems: Vec::new(),
            image: false,
            emulator: false,
            remote: String::new(),
        }
    }

    pub(crate) fn entry(n: u8, system: &str, sha1: Option<&str>) -> Item {
        Item {
            id: ruya_ids::rom_item(&ruya_ids::entry_id_from([n; ruya_ids::ENTRY_ID_BYTES])),
            kind: Kind::Game,
            title: format!("Entry {n}"),
            source: Source::Rom,
            launch: String::new(),
            art: Vec::new(),
            last_played: 0,
            added: 0,
            play: None,
            declared: Vec::new(),
            rom: Some(RomInfo {
                system: system.into(),
                system_name: system.into(),
                region: None,
                members: 1,
                discs: 1,
                available: true,
                location: Some(ruya_ids::INTERNAL_LOCATION.into()),
                sha1: sha1.map(str::to_owned),
                size: 1,
                ports: Vec::new(),
            }),
            systems: Vec::new(),
            image: false,
            emulator: false,
            remote: String::new(),
        }
    }

    fn matches(item: &Item) -> Vec<String> {
        item.play
            .as_ref()
            .unwrap()
            .requires_rom
            .as_ref()
            .unwrap()
            .matches
            .clone()
            .expect("linked")
    }

    fn labels(item: &Item) -> Vec<(String, String)> {
        let rom = item.play.as_ref().unwrap().requires_rom.as_ref().unwrap();
        rom.match_labels.clone().into_iter().collect()
    }

    fn ports(item: &Item) -> Vec<String> {
        item.rom.as_ref().unwrap().ports.clone()
    }

    #[test]
    fn a_port_with_no_entry_needs_one_and_has_no_match() {
        let mut flatpak = vec![port("needs", &[A])];
        let mut roms = vec![entry(1, "megadrive", Some(C)), entry(2, "nes", Some(A))];
        link(&mut flatpak, &mut roms);
        assert!(
            matches(&flatpak[0]).is_empty(),
            "another SHA-1, another system"
        );
        assert!(roms.iter().all(|r| ports(r).is_empty()));
    }

    #[test]
    fn several_matches_are_in_the_launchers_pick_order_and_link_back() {
        let mut flatpak = vec![port("dx", &[A, B])];
        // Entry 3 holds B (rank 1); entries 9 and 4 hold A (rank 0): 4 before 9 (lower id).
        let mut roms = vec![
            entry(3, "megadrive", Some(B)),
            entry(9, "megadrive", Some(A)),
            entry(4, "megadrive", Some(A)),
            entry(5, "megadrive", None),
        ];
        link(&mut flatpak, &mut roms);
        assert_eq!(
            matches(&flatpak[0]),
            [roms[2].id.clone(), roms[1].id.clone(), roms[0].id.clone()]
        );
        for r in &roms[..3] {
            assert_eq!(ports(r), ["flatpak:play.dx"]);
        }
        assert!(ports(&roms[3]).is_empty(), "no primary SHA-1: no link");
    }

    /// Library1 `MatchRom`: a requirement on its own matches what an installed port of it does.
    #[test]
    fn a_requirement_alone_matches_as_an_installed_port_does() {
        let mut roms = vec![
            entry(3, "megadrive", Some(B)),
            entry(9, "megadrive", Some(A)),
            entry(4, "megadrive", Some(A)),
            entry(5, "nes", Some(A)),
            entry(6, "megadrive", Some(C)),
            entry(7, "megadrive", None),
        ];
        let mut installed = vec![port("dx", &[A, B])];
        let need = |item: &Item| {
            let play = item.play.as_ref().unwrap();
            play.requires_rom.as_ref().unwrap().need.clone()
        };
        link(&mut installed, &mut roms);
        let alone = super::matches(&need(&installed[0]), &roms);
        assert_eq!(alone, [2, 1, 0].map(|n: usize| roms[n].id.clone()));
        assert_eq!(alone, matches(&installed[0]));
        let missing = "d".repeat(40);
        assert!(super::matches(&need(&port("other", &[&missing])), &roms).is_empty());
    }

    #[test]
    fn a_requirement_is_only_what_a_package_could_declare() {
        let sha1s = |n: usize| -> Vec<String> { (0..n).map(|i| format!("{i:040x}")).collect() };
        for n in [1, MAX_ROM_DUMPS] {
            let need = requirement("megadrive", &sha1s(n)).unwrap();
            assert_eq!(
                (need.system.as_str(), need.sha1s()),
                ("megadrive", sha1s(n))
            );
        }
        for (system, list) in [
            ("megadrive", sha1s(0)),
            ("megadrive", sha1s(MAX_ROM_DUMPS + 1)),
            ("megadrive", vec![A.to_uppercase()]),
            ("megadrive", vec![A[1..].to_owned()]),
            ("megadrive", vec![A.into(), B.into(), A.into()]),
            ("", sha1s(1)),
            ("../nes", sha1s(1)),
            ("all", sha1s(1)),
        ] {
            assert!(requirement(system, &list).is_none(), "{system} {list:?}");
        }
    }

    /// ADR-039 amendment 3: each match has its own dump's label, a match of a dump without one has
    /// none, and the labels change neither the matches nor their order.
    #[test]
    fn each_match_has_the_label_of_the_dump_it_is() {
        let entries = || {
            vec![
                entry(3, "megadrive", Some(B)),
                entry(9, "megadrive", Some(A)),
                entry(4, "megadrive", Some(A)),
                entry(5, "megadrive", Some(C)),
                entry(6, "nes", Some(A)),
            ]
        };
        let (mut roms, mut plain) = (entries(), vec![port("dx", &[C, A, B])]);
        link(&mut plain, &mut roms);
        assert!(labels(&plain[0]).is_empty(), "the package names no label");
        // The labels would sort the other way round, and one is another dump's SHA-1.
        let dumps = [(C, None), (A, Some("Z, Rev 1")), (B, Some(C))];
        let mut flatpak = vec![labelled("dx", &dumps)];
        link(&mut flatpak, &mut roms);
        assert_eq!(matches(&flatpak[0]), matches(&plain[0]));
        let id = |n: usize| roms[n].id.clone();
        assert_eq!(matches(&flatpak[0]), [id(3), id(2), id(1), id(0)]);
        assert_eq!(
            labels(&flatpak[0]),
            [
                (id(0), C.to_string()),
                (id(2), "Z, Rev 1".to_string()),
                (id(1), "Z, Rev 1".to_string())
            ],
            "by id; the entry of the dump without a label is not there"
        );
        // An entry that left takes its label with it.
        roms.remove(0);
        link(&mut flatpak, &mut roms);
        assert_eq!(labels(&flatpak[0]).len(), 2);
    }

    /// The label is a package's text: cleaned as a title is, and none when nothing is left.
    #[test]
    fn a_label_is_cleaned_like_every_outside_text() {
        for (raw, shown) in [(" U\u{7}S\u{202e}A ", Some("USA")), (" \n ", None)] {
            let mut flatpak = vec![labelled("dx", &[(A, Some(raw))])];
            link(&mut flatpak, &mut [entry(1, "megadrive", Some(A))]);
            let got = labels(&flatpak[0]).pop().map(|(_, label)| label);
            assert_eq!(got.as_deref(), shown, "{raw:?}");
        }
    }

    #[test]
    fn an_entry_used_by_two_ports_names_both_and_a_plain_app_none() {
        let mut plain = port("plain", &[A]);
        plain.play.as_mut().unwrap().requires_rom = None;
        let mut flatpak = vec![port("one", &[A]), plain, port("two", &[A])];
        let mut roms = vec![entry(1, "megadrive", Some(A))];
        link(&mut flatpak, &mut roms);
        assert_eq!(ports(&roms[0]), ["flatpak:play.one", "flatpak:play.two"]);
        assert!(flatpak[1].play.as_ref().unwrap().requires_rom.is_none());
    }

    #[test]
    fn a_new_link_replaces_the_last_one() {
        let mut flatpak = vec![port("dx", &[A])];
        let mut roms = vec![entry(1, "megadrive", Some(A))];
        link(&mut flatpak, &mut roms);
        link(&mut flatpak, &mut roms);
        assert_eq!(matches(&flatpak[0]).len(), 1, "not twice");
        assert_eq!(ports(&roms[0]).len(), 1);
        let mut gone: Vec<Item> = Vec::new();
        link(&mut flatpak, &mut gone);
        assert!(matches(&flatpak[0]).is_empty(), "the entry was deleted");
        link(&mut Vec::new(), &mut roms);
        assert!(ports(&roms[0]).is_empty(), "the port was removed");
    }
}
