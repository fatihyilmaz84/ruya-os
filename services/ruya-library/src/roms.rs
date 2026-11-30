//! The ROM collection's entries as Library items (ADR-048 point 7, A8; RUY-144). The collection is
//! ruya-gamedata's (org.ruyaos.GameData1, internal); this service reads it with `ListEntries` only,
//! in pages of `PAGE`, and makes one item per entry: a multi-disc or cue/bin set is ONE item. Pure:
//! the pages come in through `read_all`'s reader (the bus call is `main.rs`'s), the systems' names
//! as `SystemNames`.
//!
//! An entry's record is outside data: its title and region go through `catalog::clip` (an archive's
//! name is untrusted, RUY-1304), its id and system through `ruya_ids`, and a record that is not an
//! entry is left out alone, never the whole page.

use std::collections::HashMap;

use zbus::zvariant::Value;

use crate::catalog::{self, Item, Kind, Source};
use crate::dbus::Dict;

/// The page size `ListEntries` caps at (api/dbus/org.ruyaos.GameData1.xml): one call per 500
/// entries, so a collection of 40 is one call.
pub const PAGE: u32 = 500;

/// What a ROM item carries beyond an item's keys (Library1 "extra keys of a ROM").
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RomInfo {
    /// Its system id (`systems.toml`).
    pub system: String,
    /// The system's display name; the id when the systems file does not name it.
    pub system_name: String,
    pub region: Option<String>,
    /// Its files (a cue and its bins, an m3u and its discs).
    pub members: u32,
    /// How many discs the set is (`discs`), at least 1.
    pub discs: u32,
    /// GameData1's `available`: every member is there now.
    pub available: bool,
    /// The primary member's SHA-1 (the record's `hashes.sha1`, lowercase hex); `None` when the
    /// record has none that is valid. Not served: a recomp's `requires.rom` is matched against it
    /// (ADR-048 A13.2, PW-1b).
    pub sha1: Option<String>,
}

/// The systems' display names by id (from `systems.toml`, read once at start).
#[derive(Debug, Clone, Default)]
pub struct SystemNames(HashMap<String, String>);

impl SystemNames {
    pub fn new<'a>(pairs: impl IntoIterator<Item = (&'a str, &'a str)>) -> SystemNames {
        SystemNames(
            pairs
                .into_iter()
                .map(|(id, name)| (id.to_owned(), name.to_owned()))
                .collect(),
        )
    }

    /// The name of `id`, else `id` itself.
    pub fn name_of<'a>(&'a self, id: &'a str) -> &'a str {
        self.0.get(id).map_or(id, String::as_str)
    }
}

/// Every entry of the collection: `page(offset, limit)` is one `ListEntries` call, asked with
/// `limit` = `PAGE` until a page holds fewer than that. The first failed page fails the read (the
/// caller keeps the list it had: a half list would drop games that are there).
pub fn read_all<E>(mut page: impl FnMut(u32, u32) -> Result<Vec<Dict>, E>) -> Result<Vec<Dict>, E> {
    let mut all: Vec<Dict> = Vec::new();
    loop {
        let Ok(offset) = u32::try_from(all.len()) else {
            return Ok(all);
        };
        let got = page(offset, PAGE)?;
        let full = got.len() >= PAGE as usize;
        all.extend(got);
        if !full {
            return Ok(all);
        }
    }
}

/// How many discs a set of these member names is: one per cue or gdi member (each describes one
/// disc and its tracks); without any, with an m3u member every other member is a disc image; else
/// one (a single file). At least 1.
pub fn discs(members: &[String]) -> u32 {
    let ext = |name: &str| {
        name.rsplit_once('.')
            .map(|(_, e)| e.to_ascii_lowercase())
            .unwrap_or_default()
    };
    let heads = members
        .iter()
        .filter(|n| matches!(ext(n).as_str(), "cue" | "gdi"))
        .count();
    let lists = members.iter().filter(|n| ext(n) == "m3u").count();
    let n = if heads > 0 {
        heads
    } else if lists > 0 {
        members.len() - lists
    } else {
        1
    };
    u32::try_from(n.max(1)).unwrap_or(u32::MAX)
}

fn text<'a>(record: &'a Dict, key: &str) -> Option<&'a str> {
    let value: &Value = record.get(key)?;
    <&str>::try_from(value).ok()
}

/// The Library item of one `ListEntries` record (the GameData1 Entry record), or `None` when it is
/// not an entry: an id that is not an entry id, a system id outside the grammar, a title that is
/// empty once cleaned, no members.
pub fn item_of(record: &Dict, names: &SystemNames) -> Option<Item> {
    let id = text(record, "id").filter(|id| ruya_ids::valid_entry_id(id))?;
    let system = text(record, "system").filter(|s| ruya_ids::valid_system_id(s))?;
    let title = text(record, "title").and_then(catalog::clip)?;
    let region = text(record, "region").and_then(catalog::clip);
    let members: Vec<(String, u64, HashMap<String, String>)> =
        Vec::try_from(record.get("members")?.try_clone().ok()?).ok()?;
    if members.is_empty() {
        return None;
    }
    let names_of: Vec<String> = members.into_iter().map(|(name, _, _)| name).collect();
    let sha1 = record
        .get("hashes")
        .and_then(|v| v.try_clone().ok())
        .and_then(|v| HashMap::<String, String>::try_from(v).ok())
        .and_then(|mut hashes| hashes.remove("sha1"))
        .filter(|sha1| ruya_ids::valid_sha1(sha1));
    // Fail closed: a record that does not say its files are there is shown as not there.
    let available = record
        .get("available")
        .and_then(|v| v.try_clone().ok())
        .and_then(|v| bool::try_from(v).ok())
        .unwrap_or(false);
    Some(Item {
        id: ruya_ids::rom_item(id),
        kind: Kind::Game,
        title,
        source: Source::Rom,
        // No Play yet (RUY-453, RUY-838): nothing for Session1 to start.
        launch: String::new(),
        // A neutral placeholder until the artwork helper exists (ADR-048 A5).
        art: Vec::new(),
        last_played: 0,
        play: None,
        declared: Vec::new(),
        rom: Some(RomInfo {
            system: system.to_owned(),
            system_name: names.name_of(system).to_owned(),
            region,
            members: u32::try_from(names_of.len()).unwrap_or(u32::MAX),
            discs: discs(&names_of),
            available,
            sha1,
        }),
        systems: Vec::new(),
    })
}

/// The items of the records, and how many records were left out (`item_of`).
pub fn items(records: &[Dict], names: &SystemNames) -> (Vec<Item>, usize) {
    let items: Vec<Item> = records.iter().filter_map(|r| item_of(r, names)).collect();
    let left_out = records.len() - items.len();
    (items, left_out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use zbus::zvariant::OwnedValue;

    fn entry_id(n: u8) -> String {
        ruya_ids::entry_id_from([n; ruya_ids::ENTRY_ID_BYTES])
    }

    fn owned(v: Value<'static>) -> OwnedValue {
        OwnedValue::try_from(v).unwrap()
    }

    /// A GameData1 Entry record of entry `n`, with these member names.
    fn record(n: u8, title: &str, members: &[&str], available: bool) -> Dict {
        let hashes = || HashMap::from([("sha1".to_owned(), "a".repeat(40))]);
        let members: Vec<(String, u64, HashMap<String, String>)> = members
            .iter()
            .map(|m| ((*m).to_owned(), 10, hashes()))
            .collect();
        Dict::from([
            ("id".to_owned(), owned(Value::from(entry_id(n)))),
            ("title".to_owned(), owned(Value::from(title.to_owned()))),
            ("system".to_owned(), owned(Value::from("psx"))),
            ("hashes".to_owned(), owned(Value::from(hashes()))),
            ("members".to_owned(), owned(Value::from(members))),
            ("available".to_owned(), owned(Value::from(available))),
        ])
    }

    fn names() -> SystemNames {
        SystemNames::new([("psx", "PlayStation")])
    }

    #[test]
    fn an_entry_is_one_game_and_a_set_is_one_item() {
        let set = record(
            1,
            "Ashen Odyssey",
            &[
                "Ashen Odyssey.m3u",
                "Ashen Odyssey (Disc 1).cue",
                "Ashen Odyssey (Disc 1).bin",
                "Ashen Odyssey (Disc 2).cue",
                "Ashen Odyssey (Disc 2).bin",
            ],
            true,
        );
        let (items, left_out) = items(&[set, record(2, "Plain", &["Plain.bin"], true)], &names());
        assert_eq!(left_out, 0);
        assert_eq!(
            items.len(),
            2,
            "five files are one item, one file is another"
        );
        let rom = items[0].rom.as_ref().unwrap();
        assert_eq!(items[0].id, format!("rom:{}", entry_id(1)));
        assert_eq!(items[0].source, Source::Rom);
        assert_eq!(items[0].kind, Kind::Game);
        assert_eq!(items[0].launch, "", "nothing Session1 could start");
        assert_eq!((rom.members, rom.discs), (5, 2));
        assert_eq!(rom.system, "psx");
        assert_eq!(rom.system_name, "PlayStation");
        assert!(rom.available);
        assert!(items[0].declared.is_empty(), "a ROM declares no key");
        assert_eq!(
            rom.sha1.as_deref(),
            Some("a".repeat(40).as_str()),
            "the primary sha1 is kept (PW-1b)"
        );
    }

    #[test]
    fn a_missing_or_malformed_sha1_is_none() {
        let mut r = record(13, "No hash", &["n.bin"], true);
        r.remove("hashes");
        assert_eq!(item_of(&r, &names()).unwrap().rom.unwrap().sha1, None);
        let bad = HashMap::from([("sha1".to_owned(), "../not-hex".to_owned())]);
        r.insert("hashes".into(), owned(Value::from(bad)));
        assert_eq!(item_of(&r, &names()).unwrap().rom.unwrap().sha1, None);
    }

    #[test]
    fn a_set_with_an_absent_member_is_unavailable() {
        let item = item_of(&record(3, "Away", &["a.cue", "a.bin"], false), &names()).unwrap();
        assert!(
            !crate::games::available(&item),
            "its installation is not available"
        );
        assert!(!item.rom.unwrap().available);
        // A record that does not say so is not shown as there.
        let mut silent = record(4, "Silent", &["s.bin"], true);
        silent.remove("available");
        assert!(!item_of(&silent, &names()).unwrap().rom.unwrap().available);
    }

    #[test]
    fn a_hostile_title_is_cleaned_and_an_empty_one_left_out() {
        let long = format!("  Evil\u{1b}[2J\u{7}\nGame{}  ", "x".repeat(200));
        let item = item_of(&record(5, &long, &["e.bin"], true), &names()).unwrap();
        assert!(item.title.starts_with("Evil[2JGame"), "{}", item.title);
        assert!(!item.title.chars().any(char::is_control));
        assert_eq!(item.title.chars().count(), catalog::MAX_TEXT_CHARS);
        assert!(item_of(&record(6, " \u{7}\t ", &["e.bin"], true), &names()).is_none());
    }

    #[test]
    fn a_record_that_is_not_an_entry_is_left_out_alone() {
        let good = record(7, "Good", &["g.bin"], true);
        let mut bad_id = record(8, "Bad id", &["b.bin"], true);
        bad_id.insert("id".into(), owned(Value::from("../../etc")));
        let mut bad_system = record(9, "Bad system", &["b.bin"], true);
        bad_system.insert("system".into(), owned(Value::from("PSX/..")));
        let empty = record(10, "No files", &[], true);
        let mut wrong_type = record(11, "Wrong", &["w.bin"], true);
        wrong_type.insert("members".into(), owned(Value::from("w.bin")));
        let (items, left_out) = items(&[good, bad_id, bad_system, empty, wrong_type], &names());
        assert_eq!(left_out, 4);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].title, "Good");
    }

    #[test]
    fn an_unnamed_system_reads_as_its_id_and_a_region_is_kept() {
        let mut r = record(12, "Kart", &["k.sfc"], true);
        r.insert("system".into(), owned(Value::from("snes")));
        r.insert("region".into(), owned(Value::from(" Europe\u{7} ")));
        let rom = item_of(&r, &names()).unwrap().rom.unwrap();
        assert_eq!(rom.system_name, "snes");
        assert_eq!(rom.region.as_deref(), Some("Europe"));
        assert_eq!(rom.discs, 1);
    }

    #[test]
    fn discs_count_the_disc_descriptors_else_the_list_else_one() {
        let n = |names: &[&str]| discs(&names.iter().map(|s| s.to_string()).collect::<Vec<_>>());
        assert_eq!(n(&["game.sfc"]), 1);
        assert_eq!(
            n(&["Game.cue", "Game (Track 1).bin", "Game (Track 2).bin"]),
            1
        );
        assert_eq!(n(&["Game.gdi", "track01.bin", "track02.raw"]), 1);
        assert_eq!(
            n(&[
                "g.m3u",
                "g (Disc 1).chd",
                "g (Disc 2).chd",
                "g (Disc 3).chd"
            ]),
            3
        );
        assert_eq!(n(&["G.M3U", "d1.CUE", "d1.bin", "d2.cue", "d2.bin"]), 2);
        assert_eq!(n(&["only.m3u"]), 1);
        assert_eq!(n(&[]), 1);
        assert_eq!(n(&["noextension"]), 1);
    }

    /// Paging past 500: a collection of 1201 entries is three calls (500, 500, 201), each asked
    /// at the next offset with the cap; one of 500 is two (the second is empty); one of 40 is one.
    #[test]
    fn paging_reads_past_500_in_calls_of_500() {
        let collection = |size: usize| {
            move |offset: u32, limit: u32| -> Result<Vec<Dict>, String> {
                let start = (offset as usize).min(size);
                let end = (start + limit as usize).min(size);
                Ok((start..end).map(|_| Dict::new()).collect())
            }
        };
        for (size, calls) in [(1201, 3), (500, 2), (40, 1), (0, 1)] {
            let mut asked = Vec::new();
            let source = collection(size);
            let all = read_all(|offset, limit| {
                asked.push((offset, limit));
                source(offset, limit)
            })
            .unwrap();
            assert_eq!(all.len(), size);
            assert_eq!(asked.len(), calls, "{size}");
            for (n, (offset, limit)) in asked.iter().enumerate() {
                assert_eq!((*offset, *limit), (n as u32 * PAGE, PAGE));
            }
        }
        // A failing page fails the read: the caller keeps its list.
        let mut n = 0;
        let failed = read_all(|_, _| {
            n += 1;
            if n == 2 {
                Err("gone")
            } else {
                Ok((0..PAGE).map(|_| Dict::new()).collect())
            }
        });
        assert!(matches!(failed, Err("gone")));
    }
}
