//! When each item first showed up (`added` of an item record, RUY-1880: the Home row Recently
//! added). One first-seen store for every source, the same rule everywhere (the contract's "When
//! an item arrived"): a source's own time moves on an update, and a ROM's import time is
//! GameData1's, which this service may not call.
//!
//! Each source has a baseline: what its first successful read lists gets 0 (unknown), so a fresh
//! image, a reset or a new profile never fills Recently added with what was already there. An item
//! of a later read gets that read's time; an item a complete read no longer lists loses its
//! record (a reinstall is new again). Only a complete read (`Scan::complete`) sets a baseline or
//! drops a record: an incomplete one says nothing about what it does not list, though an item it
//! lists for the first time after the baseline is still new. An item that is there but not ready
//! (`Scan::not_ready`, a Steam game being updated) keeps its record. The baselines are the Flatpak
//! scan (`Scope::Flatpak`: both installations listed), the ROM collection (`Scope::Rom`) and, per
//! profile, its Steam list (`Scope::Steam`).
//!
//! One file, `<dir>/added.console.json` (`ADDED_FILE`: a name with a dot is no profile id, as
//! `choices::CONSOLE_FILE`), format 1: `{"format":1,"baseline":["flatpak","rom","steam:<profile>"],
//! "console":{"<item id>":secs},"steam":{"<profile>":{"<item id>":secs}}}`. 0 is a record too (an
//! item of a baseline). At most `MAX_IDS` ids are kept in all; an item past that reads 0. Stored
//! through `store.rs` like the choices.

use std::collections::{BTreeMap, BTreeSet};
use std::path::PathBuf;

use serde_json::json;

use crate::catalog::Scan;
use crate::choices::Status;
use crate::store::{document, object, Store, Stored};
use ruya_ids::{parse_item, valid_profile_id, ItemId};

/// The file in the library's state folder.
pub const ADDED_FILE: &str = "added.console.json";
const FORMAT: u64 = 1;
/// Before the profile's id in the baseline of its Steam list.
const STEAM_BASELINE: &str = "steam:";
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
            Scope::Steam(profile) => format!("{STEAM_BASELINE}{profile}"),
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

    /// What `scan`, a read of `scope` at `now`, says. True when the state changed.
    pub fn read(&mut self, scope: Scope<'_>, scan: &Scan, now: i64) -> bool {
        let listed: BTreeSet<&str> = scan.items.iter().map(|i| i.id.as_str()).collect();
        let not_ready: BTreeSet<&str> = scan.not_ready.iter().map(String::as_str).collect();
        // The first complete read of a source is its baseline: what is there is unknown.
        if !scan.complete && !self.baseline.contains(&scope.baseline()) {
            return false;
        }
        let first = scan.complete && self.baseline.insert(scope.baseline());
        let stamp = if first { 0 } else { now };
        let mut total = self.count();
        let records = match scope {
            Scope::Steam(profile) => self.steam.entry(profile.to_owned()).or_default(),
            Scope::Flatpak | Scope::Rom => &mut self.console,
        };
        let before = records.len();
        if scan.complete {
            records.retain(|id, _| {
                !scope.owns(id) || listed.contains(id.as_str()) || not_ready.contains(id.as_str())
            });
        }
        total -= before - records.len();
        let mut changed = first || records.len() != before;
        // At the baseline what is there but not ready is there too.
        let new = listed.iter().chain(not_ready.iter().filter(|_| first));
        for &id in new {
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

    /// The profiles with a Steam record or baseline.
    fn profiles(&self) -> BTreeSet<String> {
        self.baseline
            .iter()
            .filter_map(|b| b.strip_prefix(STEAM_BASELINE))
            .chain(self.steam.keys().map(String::as_str))
            .map(str::to_owned)
            .collect()
    }

    /// Drops the Steam record and baseline of the profiles `gone`: who of them had one.
    fn drop_profiles(&mut self, gone: &BTreeSet<String>) -> BTreeSet<String> {
        let dropped = &self.profiles() & gone;
        for profile in &dropped {
            self.baseline.remove(&Scope::Steam(profile).baseline());
            self.steam.remove(profile);
        }
        dropped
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
                    Some(s) if s.strip_prefix(STEAM_BASELINE).is_some_and(valid_profile_id) => {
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

    /// The profiles with a Steam record or baseline; none when the store cannot be read (logged by
    /// `store.rs`).
    pub fn profiles(&self) -> BTreeSet<String> {
        Store::load(&self.path)
            .map(|state: AddedState| state.profiles())
            .unwrap_or_default()
    }

    /// Drops the Steam record and baseline of the profiles `gone` (ADR-062): who of them had one,
    /// nobody when the store cannot be written (logged by `store.rs`; the next answer of Profiles1
    /// tries again).
    pub fn drop_profiles(&self, gone: &BTreeSet<String>) -> BTreeSet<String> {
        let mut dropped = BTreeSet::new();
        let stored = self.store.change(&self.path, |state: &mut AddedState| {
            dropped = state.drop_profiles(gone);
            Ok(!dropped.is_empty())
        });
        stored.map(|_| dropped).unwrap_or_default()
    }

    /// The store takes `scan`, a read of `scope` (its baseline, its new items, its gone ones),
    /// and sets `added` of its items. When the store cannot be written the items still get what is
    /// known (logged by `store.rs`); it is then not kept.
    pub fn stamp(&self, scope: Scope<'_>, scan: &mut Scan) {
        let now = (self.clock)();
        let mut known = None;
        let stored: Result<AddedState, Status> = self
            .store
            .change(&self.path, |state: &mut AddedState| {
                let changed = state.read(scope, scan, now);
                known = Some(state.clone());
                Ok(changed)
            })
            .map(|(_, state)| state);
        let state = stored.ok().or(known).unwrap_or_default();
        for item in &mut scan.items {
            item.added = state.added(scope, &item.id);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::{Item, Kind, Source};
    use std::sync::atomic::{AtomicI64, Ordering};
    use std::sync::Arc;

    fn read(state: &mut AddedState, scope: Scope<'_>, ids: &[&str], now: i64) -> bool {
        state.read(scope, &scan(ids, true), now)
    }

    fn scan(ids: &[&str], complete: bool) -> Scan {
        Scan {
            items: items(ids),
            not_ready: Vec::new(),
            complete,
        }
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
                emulator: false,
                remote: String::new(),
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
        let mut first = scan(&["flatpak:a.A"], true);
        added.stamp(Scope::Flatpak, &mut first);
        assert_eq!(times(&first), [0], "a first scan");
        now.store(200, Ordering::SeqCst);
        let mut later = scan(&["flatpak:a.A", "flatpak:b.B"], true);
        added.stamp(Scope::Flatpak, &mut later);
        assert_eq!(times(&later), [0, 200]);
        // A new store on the same folder (a restart) sees both.
        now.store(300, Ordering::SeqCst);
        let mut again = scan(&["flatpak:a.A", "flatpak:b.B", "flatpak:c.C"], true);
        make().stamp(Scope::Flatpak, &mut again);
        assert_eq!(times(&again), [0, 200, 300]);
    }

    fn times(scan: &Scan) -> Vec<i64> {
        scan.items.iter().map(|i| i.added).collect()
    }

    #[test]
    fn an_incomplete_read_sets_no_baseline_and_drops_nothing() {
        let mut s = AddedState::default();
        // Before the baseline it changes nothing.
        assert!(!s.read(Scope::Flatpak, &scan(&["flatpak:a.A"], false), 100));
        assert_eq!(s, AddedState::default());
        read(&mut s, Scope::Flatpak, &["flatpak:a.A"], 200);
        read(&mut s, Scope::Flatpak, &["flatpak:a.A", "flatpak:b.B"], 300);
        // After it: what is not listed stays, what is new is new.
        assert!(s.read(Scope::Flatpak, &scan(&["flatpak:c.C"], false), 400));
        assert_eq!(s.added(Scope::Flatpak, "flatpak:b.B"), 300);
        assert_eq!(s.added(Scope::Flatpak, "flatpak:c.C"), 400);
        assert!(s.console.contains_key("flatpak:a.A"));
    }

    #[test]
    fn an_item_that_is_not_ready_keeps_its_record() {
        let mut s = AddedState::default();
        let p = Scope::Steam("p1");
        let waiting = |ids: &[&str], not_ready: &str| Scan {
            not_ready: vec![not_ready.to_owned()],
            ..scan(ids, true)
        };
        // Updating at the baseline: there already, so unknown, not new once it is ready.
        s.read(p, &waiting(&[], "steam:5"), 100);
        read(&mut s, p, &["steam:5", "steam:7"], 200);
        assert_eq!(s.added(p, "steam:5"), 0);
        assert_eq!(s.added(p, "steam:7"), 200);
        // Updating later: the record stays.
        s.read(p, &waiting(&["steam:5"], "steam:7"), 300);
        read(&mut s, p, &["steam:5", "steam:7"], 400);
        assert_eq!(s.added(p, "steam:7"), 200);
        // A first download after the baseline is new when it is ready, not before.
        s.read(p, &waiting(&["steam:5", "steam:7"], "steam:9"), 500);
        read(&mut s, p, &["steam:5", "steam:7", "steam:9"], 600);
        assert_eq!(s.added(p, "steam:9"), 600);
    }

    #[test]
    fn a_store_that_cannot_be_written_still_serves_the_known_times() {
        let dir = tempfile::tempdir().unwrap();
        let now = Arc::new(AtomicI64::new(100));
        let clock = now.clone();
        let added = Added::new(dir.path()).with_clock(move || clock.load(Ordering::SeqCst));
        added.stamp(Scope::Flatpak, &mut scan(&["flatpak:a.A"], true));
        now.store(200, Ordering::SeqCst);
        added.stamp(
            Scope::Flatpak,
            &mut scan(&["flatpak:a.A", "flatpak:b.B"], true),
        );
        // A folder in the temporary file's place: no write can happen.
        std::fs::create_dir(dir.path().join(format!("{ADDED_FILE}.tmp"))).unwrap();
        now.store(300, Ordering::SeqCst);
        let mut read = scan(&["flatpak:b.B", "flatpak:c.C"], true);
        added.stamp(Scope::Flatpak, &mut read);
        assert_eq!(times(&read), [200, 300]);
    }
}
