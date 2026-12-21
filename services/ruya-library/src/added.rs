//! When each item first showed up (`added` of an item record, RUY-1880: the Home row Recently
//! added). One first-seen store for every source, the same rule everywhere (the contract's "When
//! an item arrived"): a source's own time moves on an update, and a ROM's import time is
//! GameData1's, which this service may not call.
//!
//! Each source has a baseline: what its first successful read lists gets 0 (unknown), so a fresh
//! image, a reset or a new profile never fills Recently added with what was already there. An item
//! of a later read gets that read's time; an item a successful read no longer lists loses its
//! record (a reinstall is new again). A failed read changes nothing, and `read` is only called for
//! a good one. The baselines are the Flatpak scan (`Scope::Flatpak`: both installations listed),
//! the ROM collection (`Scope::Rom`) and, per profile, its Steam list (`Scope::Steam`).
//!
//! One file, `<dir>/added.console.json` (`ADDED_FILE`: a name with a dot is no profile id, as
//! `choices::CONSOLE_FILE`), format 1: `{"format":1,"baseline":["flatpak","rom","steam:<profile>"],
//! "console":{"<item id>":secs},"steam":{"<profile>":{"<item id>":secs}}}`. 0 is a record too (an
//! item of a baseline). At most `MAX_IDS` ids are kept in all; an item past that reads 0. Stored
//! through `store.rs` like the choices.

use std::collections::{BTreeMap, BTreeSet};
use std::path::PathBuf;

use serde_json::json;

use crate::catalog::Item;
use crate::choices::Status;
use crate::store::{document, object, Store, Stored};
use ruya_ids::{parse_item, valid_profile_id, ItemId};

/// The file in the library's state folder.
pub const ADDED_FILE: &str = "added.console.json";
const FORMAT: u64 = 1;
/// The most item ids remembered in all (a library of thousands of games is far below).
pub const MAX_IDS: usize = 16384;
/// A record is an item id and a time: 16384 of them fit in 2 MiB.
const MAX_BYTES: u64 = 2 * 1024 * 1024;

/// Which source a read is of.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Scope<'a> {
    /// The system and the image's installations, both listed.
    Flatpak,
    /// The ROM collection.
    Rom,
    /// One profile's Steam list.
    Steam(&'a str),
}

impl Scope<'_> {
    /// The entry of `baseline`.
    fn baseline(self) -> String {
        match self {
            Scope::Flatpak => "flatpak".to_owned(),
            Scope::Rom => "rom".to_owned(),
            Scope::Steam(profile) => format!("steam:{profile}"),
        }
    }

    /// Whether the console's records of `id` are this scope's (Flatpak and ROM share a map).
    fn owns(self, id: &str) -> bool {
        match self {
            Scope::Flatpak => matches!(parse_item(id), Some(ItemId::Flatpak(_))),
            Scope::Rom => matches!(parse_item(id), Some(ItemId::Rom(_))),
            Scope::Steam(_) => true,
        }
    }
}

/// What the file holds.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AddedState {
    baseline: BTreeSet<String>,
    console: BTreeMap<String, i64>,
    steam: BTreeMap<String, BTreeMap<String, i64>>,
}

impl AddedState {
    fn count(&self) -> usize {
        self.console.len() + self.steam.values().map(BTreeMap::len).sum::<usize>()
    }

    /// A successful read of `scope` that lists `ids`, at `now`. True when the state changed.
    pub fn read<'a>(
        &mut self,
        scope: Scope<'_>,
        ids: impl IntoIterator<Item = &'a str>,
        now: i64,
    ) -> bool {
        let current: BTreeSet<&str> = ids.into_iter().collect();
        // The first read of a source is its baseline: what is there is unknown.
        let first = self.baseline.insert(scope.baseline());
        let stamp = if first { 0 } else { now };
        let mut total = self.count();
        let records = match scope {
            Scope::Steam(profile) => self.steam.entry(profile.to_owned()).or_default(),
            Scope::Flatpak | Scope::Rom => &mut self.console,
        };
        let before = records.len();
        records.retain(|id, _| !scope.owns(id) || current.contains(id.as_str()));
        total -= before - records.len();
        let mut changed = first || records.len() != before;
        for id in current {
            if total >= MAX_IDS {
                break;
            }
            if !records.contains_key(id) {
                records.insert(id.to_owned(), stamp);
                total += 1;
                changed = true;
            }
        }
        if let Scope::Steam(profile) = scope {
            if self.steam.get(profile).is_some_and(BTreeMap::is_empty) {
                self.steam.remove(profile);
            }
        }
        changed
    }

    /// When `id` of `scope` first showed up: 0 when unknown (a baseline item, or none).
    pub fn added(&self, scope: Scope<'_>, id: &str) -> i64 {
        match scope {
            Scope::Steam(profile) => self.steam.get(profile).and_then(|m| m.get(id)),
            Scope::Flatpak | Scope::Rom => self.console.get(id),
        }
        .copied()
        .unwrap_or(0)
    }
}

/// The `{item id: secs}` object `map` is: every time a whole number of seconds, 0 or more.
fn times(
    map: &serde_json::Map<String, serde_json::Value>,
) -> Result<BTreeMap<String, i64>, String> {
    map.iter()
        .map(|(id, secs)| match secs.as_i64().filter(|s| *s >= 0) {
            Some(secs) => Ok((id.clone(), secs)),
            None => Err(format!("{id:?} has no time")),
        })
        .collect()
}

/// `times` of the records `items` holds, every id one of the sources `kind` accepts.
fn records(
    items: &serde_json::Map<String, serde_json::Value>,
    kind: impl Fn(&ItemId<'_>) -> bool,
) -> Result<BTreeMap<String, i64>, String> {
    let records = times(items)?;
    match records
        .keys()
        .find(|id| !parse_item(id).as_ref().is_some_and(&kind))
    {
        Some(id) => Err(format!("{id:?} is not an item of its source")),
        None => Ok(records),
    }
}

impl Stored for AddedState {
    const MAX_BYTES: u64 = MAX_BYTES;

    fn parse(bytes: &[u8]) -> Result<Self, String> {
        let v = document(bytes, FORMAT)?;
        let baseline: BTreeSet<String> = match v.get("baseline") {
            None => BTreeSet::new(),
            Some(list) => list
                .as_array()
                .ok_or("baseline is not a list")?
                .iter()
                .map(|s| match s.as_str() {
                    Some(s @ ("flatpak" | "rom")) => Ok(s.to_owned()),
                    Some(s) if s.strip_prefix("steam:").is_some_and(valid_profile_id) => {
                        Ok(s.to_owned())
                    }
                    _ => Err(format!("{s} is no baseline")),
                })
                .collect::<Result<_, String>>()?,
        };
        let console = records(&object(&v, "console")?, |id| {
            matches!(id, ItemId::Flatpak(_) | ItemId::Rom(_))
        })?;
        let steam = object(&v, "steam")?
            .iter()
            .map(|(profile, items)| {
                if !valid_profile_id(profile) {
                    return Err(format!("{profile:?} is no profile"));
                }
                let items = items
                    .as_object()
                    .ok_or_else(|| format!("the items of {profile} are not an object"))?;
                Ok((
                    profile.clone(),
                    records(items, |id| matches!(id, ItemId::Steam(_)))?,
                ))
            })
            .collect::<Result<BTreeMap<_, _>, String>>()?;
        let state = AddedState {
            baseline,
            console,
            steam,
        };
        if state.count() > MAX_IDS {
            return Err("too many items".into());
        }
        Ok(state)
    }

    fn serialise(&self) -> Vec<u8> {
        json!({
            "format": FORMAT,
            "baseline": self.baseline,
            "console": self.console,
            "steam": self.steam,
        })
        .to_string()
        .into_bytes()
    }

    fn is_empty(&self) -> bool {
        self.baseline.is_empty() && self.console.is_empty() && self.steam.is_empty()
    }
}

/// Seconds since the epoch, now.
pub fn system_clock() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
}

/// The first-seen store of the library.
pub struct Added {
    store: Store,
    path: PathBuf,
    /// Unix seconds, now; a test passes its own.
    clock: Box<dyn Fn() -> i64 + Send + Sync>,
}

impl Added {
    pub fn new(dir: impl Into<PathBuf>) -> Added {
        let dir = dir.into();
        Added {
            path: dir.join(ADDED_FILE),
            store: Store::new(dir),
            clock: Box::new(system_clock),
        }
    }

    /// The same, with `clock` for the time.
    pub fn with_clock(mut self, clock: impl Fn() -> i64 + Send + Sync + 'static) -> Added {
        self.clock = Box::new(clock);
        self
    }

    /// Sets `added` of every item of `scope` from the store; with `read` (the read was a good
    /// one) the store takes the read first: its baseline, its new items, its gone ones. A store
    /// that cannot be written leaves the times 0 (logged by `store.rs`).
    pub fn stamp(&self, scope: Scope<'_>, items: &mut [Item], read: bool) {
        let now = (self.clock)();
        let state: Result<AddedState, Status> = self
            .store
            .change(&self.path, |state: &mut AddedState| {
                Ok(read && state.read(scope, items.iter().map(|i| i.id.as_str()), now))
            })
            .map(|(_, state)| state);
        for item in items {
            item.added = state.as_ref().map_or(0, |s| s.added(scope, &item.id));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::{Kind, Source};
    use std::sync::atomic::{AtomicI64, Ordering};
    use std::sync::Arc;

    fn read(state: &mut AddedState, scope: Scope<'_>, ids: &[&str], now: i64) -> bool {
        state.read(scope, ids.iter().copied(), now)
    }

    #[test]
    fn the_first_read_of_a_source_is_unknown_and_a_later_item_gets_its_time() {
        let mut s = AddedState::default();
        assert!(read(&mut s, Scope::Flatpak, &["flatpak:a.A"], 100));
        assert_eq!(s.added(Scope::Flatpak, "flatpak:a.A"), 0, "the baseline");
        assert!(read(
            &mut s,
            Scope::Flatpak,
            &["flatpak:a.A", "flatpak:b.B"],
            200
        ));
        assert_eq!(s.added(Scope::Flatpak, "flatpak:b.B"), 200);
        assert_eq!(s.added(Scope::Flatpak, "flatpak:a.A"), 0, "still unknown");
        assert!(!read(
            &mut s,
            Scope::Flatpak,
            &["flatpak:a.A", "flatpak:b.B"],
            300
        ));
        assert_eq!(s.added(Scope::Flatpak, "flatpak:b.B"), 200, "kept");
    }

    #[test]
    fn a_gone_item_loses_its_record_and_a_reinstall_is_new() {
        let mut s = AddedState::default();
        read(&mut s, Scope::Flatpak, &[], 1);
        read(&mut s, Scope::Flatpak, &["flatpak:b.B"], 200);
        assert!(read(&mut s, Scope::Flatpak, &[], 300));
        assert_eq!(s.added(Scope::Flatpak, "flatpak:b.B"), 0);
        read(&mut s, Scope::Flatpak, &["flatpak:b.B"], 400);
        assert_eq!(s.added(Scope::Flatpak, "flatpak:b.B"), 400);
    }

    #[test]
    fn each_source_has_its_own_baseline_and_a_read_drops_only_its_own() {
        let rom = format!(
            "rom:{}",
            ruya_ids::entry_id_from([7; ruya_ids::ENTRY_ID_BYTES])
        );
        let mut s = AddedState::default();
        read(&mut s, Scope::Flatpak, &["flatpak:a.A"], 100);
        read(&mut s, Scope::Flatpak, &["flatpak:a.A", "flatpak:b.B"], 150);
        // The ROM collection's first read comes later: its items are its baseline, not new.
        assert!(read(&mut s, Scope::Rom, &[rom.as_str()], 200));
        assert_eq!(s.added(Scope::Rom, &rom), 0);
        assert_eq!(
            s.added(Scope::Flatpak, "flatpak:b.B"),
            150,
            "not dropped by the ROM read"
        );
        read(&mut s, Scope::Flatpak, &["flatpak:a.A"], 300);
        assert_eq!(s.added(Scope::Rom, &rom), 0);
        assert!(
            s.console.contains_key(&rom),
            "a Flatpak read keeps the ROM record"
        );
    }

    #[test]
    fn steam_has_a_baseline_per_profile() {
        let mut s = AddedState::default();
        read(&mut s, Scope::Steam("p1"), &["steam:10"], 100);
        read(&mut s, Scope::Steam("p1"), &["steam:10", "steam:11"], 200);
        assert_eq!(s.added(Scope::Steam("p1"), "steam:10"), 0);
        assert_eq!(s.added(Scope::Steam("p1"), "steam:11"), 200);
        // p2 shows up later with the same game: its own baseline.
        read(&mut s, Scope::Steam("p2"), &["steam:11"], 300);
        assert_eq!(s.added(Scope::Steam("p2"), "steam:11"), 0);
        assert_eq!(s.added(Scope::Steam("p1"), "steam:11"), 200);
        assert_eq!(s.added(Scope::Steam("p3"), "steam:11"), 0, "never read");
    }

    #[test]
    fn nothing_is_remembered_past_the_cap() {
        let mut s = AddedState::default();
        read(&mut s, Scope::Steam("p1"), &[], 1);
        read(&mut s, Scope::Flatpak, &[], 1);
        let ids: Vec<String> = (0..MAX_IDS + 5).map(|n| format!("steam:{n}")).collect();
        let refs: Vec<&str> = ids.iter().map(String::as_str).collect();
        read(&mut s, Scope::Steam("p1"), &refs, 2);
        assert_eq!(s.count(), MAX_IDS);
        // The console's records count against the same cap: this one is not kept.
        read(&mut s, Scope::Flatpak, &["flatpak:a.A"], 3);
        assert_eq!(s.count(), MAX_IDS);
        assert_eq!(s.added(Scope::Flatpak, "flatpak:a.A"), 0);
        assert!(s.console.is_empty());
    }

    #[test]
    fn the_file_round_trips_and_a_garbled_one_is_refused() {
        let mut s = AddedState::default();
        read(&mut s, Scope::Flatpak, &["flatpak:a.A"], 1);
        read(&mut s, Scope::Flatpak, &["flatpak:a.A", "flatpak:b.B"], 5);
        read(&mut s, Scope::Steam("p1"), &["steam:10"], 6);
        read(&mut s, Scope::Steam("p1"), &["steam:10", "steam:11"], 7);
        assert_eq!(AddedState::parse(&s.serialise()).unwrap(), s);
        for bad in [
            r#"{"format":2}"#,
            r#"{"format":1,"baseline":["ftp"]}"#,
            r#"{"format":1,"console":{"steam:1":5}}"#,
            r#"{"format":1,"console":{"flatpak:a.A":-5}}"#,
            r#"{"format":1,"steam":{"p1":{"flatpak:a.A":5}}}"#,
            r#"{"format":1,"steam":{"../x":{"steam:1":5}}}"#,
        ] {
            assert!(AddedState::parse(bad.as_bytes()).is_err(), "{bad}");
        }
    }

    fn items(ids: &[&str]) -> Vec<Item> {
        ids.iter()
            .map(|id| Item {
                id: (*id).into(),
                kind: Kind::App,
                title: (*id).into(),
                source: Source::Flatpak,
                launch: String::new(),
                art: Vec::new(),
                last_played: 0,
                added: 0,
                play: None,
                declared: Vec::new(),
                rom: None,
                systems: Vec::new(),
                image: false,
            })
            .collect()
    }

    #[test]
    fn a_restart_keeps_the_baseline_and_the_times() {
        let dir = tempfile::tempdir().unwrap();
        let now = Arc::new(AtomicI64::new(100));
        let make = || {
            let now = now.clone();
            Added::new(dir.path()).with_clock(move || now.load(Ordering::SeqCst))
        };
        let added = make();
        let mut first = items(&["flatpak:a.A"]);
        added.stamp(Scope::Flatpak, &mut first, true);
        assert_eq!(first[0].added, 0, "a first scan");
        now.store(200, Ordering::SeqCst);
        let mut later = items(&["flatpak:a.A", "flatpak:b.B"]);
        added.stamp(Scope::Flatpak, &mut later, true);
        assert_eq!(later[1].added, 200);
        // A new store on the same folder (a restart) sees both.
        now.store(300, Ordering::SeqCst);
        let mut again = items(&["flatpak:a.A", "flatpak:b.B", "flatpak:c.C"]);
        make().stamp(Scope::Flatpak, &mut again, true);
        let times: Vec<i64> = again.iter().map(|i| i.added).collect();
        assert_eq!(times, [0, 200, 300]);
    }

    #[test]
    fn a_failed_read_sets_no_baseline_and_drops_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let now = Arc::new(AtomicI64::new(100));
        let clock = now.clone();
        let added = Added::new(dir.path()).with_clock(move || clock.load(Ordering::SeqCst));
        // A failed first read: its (empty) list is no baseline.
        let mut none = items(&[]);
        added.stamp(Scope::Flatpak, &mut none, false);
        assert!(!dir.path().join(ADDED_FILE).exists(), "nothing was stored");
        let mut first = items(&["flatpak:a.A"]);
        added.stamp(Scope::Flatpak, &mut first, true);
        assert_eq!(first[0].added, 0, "the first good read is the baseline");
        now.store(200, Ordering::SeqCst);
        let mut found = items(&["flatpak:a.A", "flatpak:b.B"]);
        added.stamp(Scope::Flatpak, &mut found, true);
        // A failed read lists nothing, and the records stay.
        now.store(300, Ordering::SeqCst);
        let mut failed = items(&[]);
        added.stamp(Scope::Flatpak, &mut failed, false);
        let mut back = items(&["flatpak:a.A", "flatpak:b.B"]);
        added.stamp(Scope::Flatpak, &mut back, true);
        assert_eq!(back[1].added, 200, "b.B kept its time");
    }
}
