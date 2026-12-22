//! The link between the `.play` ports that need the player's ROM (`requires.rom`, ADR-039
//! amendment) and the ROM collection's entries (ADR-048 point 7), both ways (RUY-1985): a port's
//! `play_rom_matches` and an entry's `rom_ports`. Pure.
//!
//! The one matching rule is the format's ([`RomRequirement::rank`] and its pick order), the rule
//! the launcher picks a held ROM by: an entry of the package's system whose primary SHA-1 is one of
//! the package's, the earliest SHA-1 of its list first, then the lowest id. ROM items are
//! console-wide, so the link is the same in every profile's view (a guest's too): consent stays per
//! profile at the ROM door, and nothing of it is here.
//!
//! Cost: one pass over the entries to index them by SHA-1, then per port only the entries of its
//! own SHA-1s (at most 16): no call, no file, no spawn.

use std::collections::HashMap;

use crate::catalog::Item;

/// An entry as the pick order takes it (`(system, primary sha1, id)`), with its index in `roms`.
type Entry<'a> = (usize, (&'a str, &'a str, &'a str));

/// Links the ports among `flatpak` with the entries among `roms`: every earlier link is replaced.
/// A port's matches are in the pick order; an entry's ports in the order of `flatpak` (the Flatpak
/// list's: title, then id). An entry without a valid primary SHA-1 matches nothing.
pub fn link(flatpak: &mut [Item], roms: &mut [Item]) {
    let found: Vec<(usize, Vec<usize>)> = {
        let mut by_sha1: HashMap<&str, Vec<Entry>> = HashMap::new();
        for (n, item) in roms.iter().enumerate() {
            if let Some(rom) = &item.rom {
                if let Some(sha1) = rom.sha1.as_deref() {
                    by_sha1
                        .entry(sha1)
                        .or_default()
                        .push((n, (rom.system.as_str(), sha1, item.id.as_str())));
                }
            }
        }
        flatpak
            .iter()
            .enumerate()
            .filter_map(|(p, item)| {
                let need = &item.play.as_ref()?.requires_rom.as_ref()?.need;
                let candidates: Vec<Entry> = need
                    .sha1
                    .iter()
                    .filter_map(|s| by_sha1.get(s.as_str()))
                    .flatten()
                    .copied()
                    .collect();
                let order = need.pick_order(candidates.iter().map(|(_, key)| *key));
                Some((p, order.into_iter().map(|i| candidates[i].0).collect()))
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
        for n in entries {
            matches.push(roms[n].id.clone());
            if let Some(rom) = roms[n].rom.as_mut() {
                rom.ports.push(port.clone());
            }
        }
        if let Some(needs) = flatpak[p]
            .play
            .as_mut()
            .and_then(|play| play.requires_rom.as_mut())
        {
            needs.matches = matches;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::{Kind, Source};
    use crate::play::{PlayInfo, PlayRom};
    use crate::roms::RomInfo;
    use ruya_play_format::manifest::{Localized, RomRequirement};

    const A: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const B: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
    const C: &str = "cccccccccccccccccccccccccccccccccccccccc";

    fn port(id: &str, sha1s: &[&str]) -> Item {
        let need = RomRequirement {
            system: "megadrive".into(),
            sha1: sha1s.iter().map(|s| s.to_string()).collect(),
            name: Localized::from([("en".to_string(), "Lanternfall".to_string())]),
            size: Some(1_048_576),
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
        }
    }

    fn entry(n: u8, system: &str, sha1: Option<&str>) -> Item {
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
                sha1: sha1.map(str::to_owned),
                size: 1,
                ports: Vec::new(),
            }),
            systems: Vec::new(),
            image: false,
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
