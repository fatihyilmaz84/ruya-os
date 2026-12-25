//! The ROM door's view of `org.ruyaos.GameData1` (ADR-048 A10 point 9, internal): the four methods
//! ruya-platform may call for it (`ListEntries`, `OpenEntry`, `SetHeld`, `OpenArt`; its `method_callers`
//! allow-list), as a
//! trait the door's flows (`roms.rs`) take, so the pure tests use a fake and the adapter (RUY-1357)
//! the bus. The records and the fds are opaque to the door: it reads an entry's id, system and
//! primary SHA-1 to check a grant and forwards the record and the fds unchanged. The manager
//! door's forwarded methods are a second trait, [`GameDataManage`] (`roms_manage.rs`). Every
//! record either door serves is rebuilt from its table (`record::served_record`, ADR-048
//! A12.2 point 2), so a record's values are read through [`RecordValue`].

use std::future::Future;

pub use crate::record::{Record, RecordValue};

/// GameData1's status strings, the ones its header lists (`api/dbus/org.ruyaos.GameData1.xml`).
/// A status the client does not know, or a call that failed on the bus, is `Failed`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GameDataStatus {
    Ok,
    InvalidArgument,
    NotFound,
    /// CancelJob's actor may not cancel that job (ADR-048 A12.2 point 1).
    NotAllowed,
    /// FixMatch, SetSystem: an import or another change of the collection runs (RUY-1399). OpenEntry: a move writes
    /// the entry's new place in this moment.
    Busy,
    /// Move's, which the shell alone calls: one of the games is open.
    InUse,
    /// OpenEntry: the entry is on a drive that is not there (ADR-048 A42 point 7).
    Unavailable,
    /// The next five are AddLocation's, `read-only` and `no-space` Move's too; the shell alone calls
    /// them (A42.1).
    Unsupported,
    ReadOnly,
    Twin,
    NoSpace,
    LimitReached,
    Failed,
}

impl GameDataStatus {
    /// Every status, in the order of GameData1's header.
    pub const ALL: [GameDataStatus; 13] = [
        GameDataStatus::Ok,
        GameDataStatus::InvalidArgument,
        GameDataStatus::NotFound,
        GameDataStatus::NotAllowed,
        GameDataStatus::Busy,
        GameDataStatus::InUse,
        GameDataStatus::Unavailable,
        GameDataStatus::Unsupported,
        GameDataStatus::ReadOnly,
        GameDataStatus::Twin,
        GameDataStatus::NoSpace,
        GameDataStatus::LimitReached,
        GameDataStatus::Failed,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            GameDataStatus::Ok => "ok",
            GameDataStatus::InvalidArgument => "invalid-argument",
            GameDataStatus::NotFound => "not-found",
            GameDataStatus::NotAllowed => "not-allowed",
            GameDataStatus::Busy => "busy",
            GameDataStatus::InUse => "in-use",
            GameDataStatus::Unavailable => "unavailable",
            GameDataStatus::Unsupported => "unsupported",
            GameDataStatus::ReadOnly => "read-only",
            GameDataStatus::Twin => "twin",
            GameDataStatus::NoSpace => "no-space",
            GameDataStatus::LimitReached => "limit-reached",
            GameDataStatus::Failed => "failed",
        }
    }

    /// The status GameData1 answered; an unknown string is `Failed` (fail closed).
    pub fn parse(status: &str) -> GameDataStatus {
        GameDataStatus::ALL
            .into_iter()
            .find(|s| s.as_str() == status)
            .unwrap_or(GameDataStatus::Failed)
    }
}

/// `ListEntries`' filter: every key given must hold.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Filter {
    pub system: Option<String>,
    /// Entries whose primary SHA-1 (the record hash, A10 point 6) is one of these.
    pub sha1s: Option<Vec<String>>,
    pub ids: Option<Vec<String>>,
}

/// One entry of a `ListEntries` page: what the door reads of it, and the record `ListRoms` serves
/// rebuilt from its table (`record::served_record`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry<R> {
    pub id: String,
    pub system: String,
    /// `hashes.sha1`, the primary member's.
    pub sha1: String,
    pub record: R,
}

/// One record of `OpenArt`: the entry, the token of its art and a read-only fd of exactly the bytes
/// that token names.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cover<F> {
    pub id: String,
    pub token: String,
    pub fd: F,
}

/// The calls of GameData1 the door makes. Each answers its entries or members, else the status it
/// gave (never `Ok`).
pub trait GameData: Sync {
    /// A value of an Entry record.
    type Value: RecordValue;
    /// The Entry record (a{sv}) as the bus carries it: its keys and values.
    type Record: Send
        + IntoIterator<Item = (String, Self::Value)>
        + FromIterator<(String, Self::Value)>;
    /// One read-only fd of a member; closed when dropped.
    type Fd: Send;

    fn list_entries(
        &self,
        filter: &Filter,
        offset: u32,
        limit: u32,
    ) -> impl Future<Output = Result<Vec<Entry<Self::Record>>, GameDataStatus>> + Send;

    /// Every member of the entry `id` in the record's order: (file name, fd). The entry is open for `holder`
    /// (`held.rs`) from then on.
    fn open_entry(
        &self,
        id: &str,
        holder: &str,
    ) -> impl Future<Output = Result<Vec<(String, Self::Fd)>, GameDataStatus>> + Send;

    /// `ids` is all that `holder` has open.
    fn set_held(
        &self,
        holder: &str,
        ids: &[String],
    ) -> impl Future<Output = Result<(), GameDataStatus>> + Send;

    /// The box art of the entries `ids` (`OpenArt`, RUY-1796, ADR-048 A33): an entry the index does
    /// not have, one without art and one whose file does not open are left out. GameData1 looks in
    /// its whole index, entries that need a system included: the door asks for an app only after its
    /// own lookup in the app's view (`roms::open_rom_art`), and checks the answer
    /// (`roms::fetch_art`).
    fn open_art(
        &self,
        ids: &[String],
    ) -> impl Future<Output = Result<Vec<Cover<Self::Fd>>, GameDataStatus>> + Send;
}

/// Who acts on a job (`CancelJob`, ADR-048 A12.2 point 1): the profile the door identified the
/// caller's connection as, and whether it is an admin. GameData1 applies the owner rule to it
/// (an admin any job, anyone else only their own) and never guesses the active profile.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Actor {
    pub profile: String,
    pub admin: bool,
}

/// `ManageList`'s filter (A12.8 ListEntries): every key given must hold.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ManageFilter {
    pub system: Option<String>,
    pub ids: Option<Vec<String>>,
    pub location: Option<String>,
    /// `unidentified`, `needs-system` or `unavailable`.
    pub state: Option<String>,
}

/// `FixMatch`'s fix: exactly one of the two.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Fix {
    Match(String),
    Title(String),
}

/// One console-wide manager setting (`SetSetting`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Setting {
    Artwork(bool),
}

/// A job as `ListJobs` answers it: (its owner, the profile that started it; its record).
pub type OwnedJob<V> = (String, Record<V>);

/// One row of `ManageSystems`: (id, name, entries, bytes).
pub type SystemCount = (String, String, u32, u64);

/// The GameData1 methods the manager door forwards (ADR-048 A12.10, A12.1 and A12.2: ManageList,
/// ManageSystems, Candidates, FixMatch, SetSystem (A36), GetSettings, SetSetting, ListJobs, CancelJob,
/// ImportAvailable, ListLocations; DeleteArtwork since RUY-1834, whose OpenArt is the ROM door's
/// [`GameData::open_art`]), as a trait so the pure tests use a fake (RUY-1364), the
/// service the bus client (`roms_dbus::GameDataClient`, RUY-1677) and the developer mock its
/// collection (`mock::MockGameData`).
/// **GameData1's XML matches these names, arguments and records**: ManageList, ManageSystems,
/// Candidates, GetSettings, SetSetting and ListLocations are served (RUY-1366; the contract test
/// holds the door's tables to GameData1's record blocks); FixMatch is served since RUY-1399, and
/// RUY-1384 adds `ListJobs() -> (s, a(sa{sv}))`, the owner profile beside each record,
/// `CancelJob(job s, profile s, admin b)` and ImportAvailable.
/// No GameData1 record carries `owner` or `mine`; the door computes `mine`. Import, Delete,
/// Move, CountMove, AddLocation and RemoveLocation are not here: the shell calls them, never ruya-platform.
/// Each answers its value, else the status it gave (never `Ok`).
pub trait GameDataManage: Sync {
    type Value: RecordValue;

    fn manage_list(
        &self,
        filter: &ManageFilter,
        offset: u32,
        limit: u32,
    ) -> impl Future<Output = Result<Vec<Record<Self::Value>>, GameDataStatus>> + Send;

    fn manage_systems(
        &self,
    ) -> impl Future<Output = Result<Vec<SystemCount>, GameDataStatus>> + Send;

    fn candidates(
        &self,
        id: &str,
        query: &str,
    ) -> impl Future<Output = Result<Vec<Record<Self::Value>>, GameDataStatus>> + Send;

    fn fix_match(
        &self,
        id: &str,
        fix: &Fix,
    ) -> impl Future<Output = Result<(), GameDataStatus>> + Send;

    /// Files the entries `ids` under `system`: a KeptEntry record per entry not filed.
    fn set_system(
        &self,
        ids: &[String],
        system: &str,
    ) -> impl Future<Output = Result<Vec<Record<Self::Value>>, GameDataStatus>> + Send;

    fn get_settings(
        &self,
    ) -> impl Future<Output = Result<Record<Self::Value>, GameDataStatus>> + Send;

    fn set_setting(
        &self,
        setting: Setting,
    ) -> impl Future<Output = Result<(), GameDataStatus>> + Send;

    /// Every job of the collection, each with its owner.
    fn list_jobs(
        &self,
    ) -> impl Future<Output = Result<Vec<OwnedJob<Self::Value>>, GameDataStatus>> + Send;

    /// Who may cancel which job is GameData1's rule (A12.1 point 5), applied to `actor`, the
    /// caller the door identified (A12.2 point 1): `NotAllowed` when it may not.
    fn cancel_job(
        &self,
        id: &str,
        actor: &Actor,
    ) -> impl Future<Output = Result<(), GameDataStatus>> + Send;

    fn import_available(&self) -> impl Future<Output = Result<bool, GameDataStatus>> + Send;

    fn list_locations(
        &self,
    ) -> impl Future<Output = Result<Vec<Record<Self::Value>>, GameDataStatus>> + Send;

    /// Every box art file goes (RUY-1834); GameData1 announces the entries that had art.
    fn delete_artwork(&self) -> impl Future<Output = Result<(), GameDataStatus>> + Send;
}

#[cfg(test)]
pub(crate) mod fake {
    //! A collection in memory: entries with their members, a counter of every call, and fds that
    //! count themselves, so a test sees what the door asked and whether it kept an fd.

    use super::*;
    use std::collections::{BTreeMap, BTreeSet};
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::{Arc, Mutex};

    /// A member's fd: counts the live ones in `live`.
    #[derive(Debug)]
    pub struct FakeFd {
        pub member: String,
        live: Arc<AtomicUsize>,
    }

    impl Drop for FakeFd {
        fn drop(&mut self) {
            self.live.fetch_sub(1, Ordering::SeqCst);
        }
    }

    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct FakeEntry {
        pub id: String,
        pub system: String,
        pub sha1: String,
        pub members: Vec<String>,
        /// Keys the record carries beside its own (a test plants a `path`).
        pub extra: Record<FakeValue>,
    }

    impl FakeEntry {
        /// The Entry record GameData1 would serve: the keys of the contract's Entry block (the
        /// values the door does not read by their signature) and `extra`.
        pub fn record(&self) -> Record<FakeValue> {
            let mut record = self.extra.clone();
            let text = |s: &str| FakeValue::Text(s.to_owned());
            record.insert("id".into(), text(&self.id));
            record.insert("title".into(), text(&format!("Title {}", self.id)));
            record.insert("system".into(), text(&self.system));
            record.insert("hashes".into(), FakeValue::Other("a{ss}"));
            record.insert("header".into(), FakeValue::Other("u"));
            record.insert("members".into(), FakeValue::Other("a(sta{ss})"));
            record.insert("discs".into(), FakeValue::Other("u"));
            record.insert("available".into(), FakeValue::Bool(true));
            // Matched unless a test plants another `identified` in `extra`.
            record
                .entry("identified".into())
                .or_insert(FakeValue::Bool(true));
            // No box art unless a test plants a token in `extra` (RUY-1796).
            record
                .entry("art".into())
                .or_insert(FakeValue::Text(String::new()));
            record
        }
    }

    #[derive(Default)]
    pub struct FakeGameData {
        pub entries: Mutex<Vec<FakeEntry>>,
        /// Entries of the index that need a system: GameData1's ListEntries never lists them, its
        /// OpenArt finds them (RUY-1798).
        pub unlisted: Mutex<Vec<FakeEntry>>,
        /// The ids of the entries on a drive that is not connected ([`Self::set_away`]).
        pub away: Mutex<Vec<String>>,
        pub lists: AtomicUsize,
        pub opens: AtomicUsize,
        pub art_opens: AtomicUsize,
        /// `open_art` answers this status instead, when set.
        pub art_fail: Mutex<Option<GameDataStatus>>,
        /// `open_art` answers these (id, token) pairs instead, each with an fd, when set: a
        /// GameData1 that does not keep to its contract.
        pub art_answer: Mutex<Option<Vec<(String, String)>>>,
        /// The ids of each `open_art`.
        pub art_asked: Mutex<Vec<Vec<String>>>,
        /// The filters `list_entries` was given.
        pub filters: Mutex<Vec<Filter>>,
        pub live: Arc<AtomicUsize>,
        /// Every call answers this status instead, when set.
        pub fail: Mutex<Option<GameDataStatus>>,
        /// Runs once inside the next `open_entry` or `open_art`, while the door waits for it (a withdrawal, an
        /// instance's end): it can take the core's lock only because the door does not hold it.
        pub on_open: Mutex<Option<Box<dyn FnOnce() + Send>>>,
        /// The next so many `open_entry` calls answer `Busy`: a move writes the index.
        pub busy: AtomicUsize,
        /// The marks, as GameData1 keeps them: by holder, what is open. An `open_entry` that fails leaves its own, as
        /// one does whose answer was lost.
        pub marks: Mutex<BTreeMap<String, BTreeSet<String>>>,
        /// How often `set_held` was called, and how many of the next calls do not arrive.
        pub held_calls: AtomicUsize,
        pub held_fails: AtomicUsize,
        /// Runs once inside the next `set_held`, before it takes effect.
        pub on_held: Mutex<Option<Box<dyn FnOnce() + Send>>>,
    }

    /// The entry id of `n` (32 hex digits).
    pub fn entry(n: u8) -> String {
        ruya_ids::entry_id_from([n; ruya_ids::ENTRY_ID_BYTES])
    }

    /// The SHA-1 of `n` (40 hex digits).
    pub fn sha1(n: u8) -> String {
        format!("{n:02x}").repeat(20)
    }

    impl FakeGameData {
        /// An entry `entry(n)` of `system` with primary SHA-1 `sha1(n)` and `members` members.
        pub fn add(&self, n: u8, system: &str, members: usize) {
            let members = (0..members).map(|m| format!("disc {m}.bin")).collect();
            self.entries.lock().expect("fake").push(FakeEntry {
                id: entry(n),
                system: system.to_owned(),
                sha1: sha1(n),
                members,
                extra: Record::new(),
            });
        }

        pub fn remove(&self, n: u8) {
            self.entries
                .lock()
                .expect("fake")
                .retain(|e| e.id != entry(n));
        }

        /// Gives the entry `entry(n)` box art with `token` ("" takes it away).
        pub fn set_art(&self, n: u8, token: &str) {
            let id = entry(n);
            for list in [&self.entries, &self.unlisted] {
                let mut list = list.lock().expect("fake");
                if let Some(e) = list.iter_mut().find(|e| e.id == id) {
                    e.extra
                        .insert("art".into(), FakeValue::Text(token.to_owned()));
                }
            }
        }

        /// Whether the drive of the entry `entry(n)` is away: the entry stays listed, with
        /// `available` false, and OpenEntry answers `unavailable`.
        pub fn set_away(&self, n: u8, away: bool) {
            let id = entry(n);
            let mut all = self.away.lock().expect("fake");
            all.retain(|e| *e != id);
            if away {
                all.push(id);
            }
        }

        /// Moves the entry `entry(n)` out of ListEntries' view: it needs a system now.
        pub fn needs_system(&self, n: u8) {
            let id = entry(n);
            let mut entries = self.entries.lock().expect("fake");
            if let Some(at) = entries.iter().position(|e| e.id == id) {
                let e = entries.remove(at);
                self.unlisted.lock().expect("fake").push(e);
            }
        }

        pub fn calls(&self) -> usize {
            self.lists.load(Ordering::SeqCst)
                + self.opens.load(Ordering::SeqCst)
                + self.art_opens.load(Ordering::SeqCst)
        }

        pub fn live_fds(&self) -> usize {
            self.live.load(Ordering::SeqCst)
        }

        fn failing(&self) -> Option<GameDataStatus> {
            *self.fail.lock().expect("fake")
        }
    }

    /// One of `n` is used up; whether there was one.
    fn one_less(n: &AtomicUsize) -> bool {
        let less = n.fetch_update(Ordering::SeqCst, Ordering::SeqCst, |n| n.checked_sub(1));
        less.is_ok()
    }

    impl FakeGameData {
        pub fn mark(&self, holder: &str, id: &str) {
            let mut marks = self.marks.lock().expect("fake");
            marks
                .entry(holder.to_owned())
                .or_default()
                .insert(id.to_owned());
        }

        /// What each holder has open.
        pub fn marked(&self) -> Vec<Vec<String>> {
            let marks = self.marks.lock().expect("fake");
            marks
                .values()
                .map(|ids| ids.iter().cloned().collect())
                .collect()
        }
    }

    impl GameData for FakeGameData {
        type Value = FakeValue;
        type Record = Record<FakeValue>;
        type Fd = FakeFd;

        async fn list_entries(
            &self,
            filter: &Filter,
            offset: u32,
            limit: u32,
        ) -> Result<Vec<Entry<Record<FakeValue>>>, GameDataStatus> {
            self.lists.fetch_add(1, Ordering::SeqCst);
            self.filters.lock().expect("fake").push(filter.clone());
            if let Some(status) = self.failing() {
                return Err(status);
            }
            let takes = |e: &FakeEntry| {
                filter.system.as_ref().is_none_or(|s| *s == e.system)
                    && filter.sha1s.as_ref().is_none_or(|l| l.contains(&e.sha1))
                    && filter.ids.as_ref().is_none_or(|l| l.contains(&e.id))
            };
            let away = self.away.lock().expect("fake");
            let record = |e: &FakeEntry| {
                let mut record = e.record();
                if away.contains(&e.id) {
                    record.insert("available".into(), FakeValue::Bool(false));
                }
                record
            };
            Ok(self
                .entries
                .lock()
                .expect("fake")
                .iter()
                .filter(|e| takes(e))
                .skip(offset as usize)
                .take(limit.min(crate::limits::MAX_PAGE) as usize)
                .map(|e| Entry {
                    id: e.id.clone(),
                    system: e.system.clone(),
                    sha1: e.sha1.clone(),
                    record: record(e),
                })
                .collect())
        }

        async fn set_held(&self, holder: &str, ids: &[String]) -> Result<(), GameDataStatus> {
            self.held_calls.fetch_add(1, Ordering::SeqCst);
            if one_less(&self.held_fails) {
                return Err(GameDataStatus::Failed);
            }
            let meanwhile = self.on_held.lock().expect("fake").take();
            if let Some(meanwhile) = meanwhile {
                meanwhile();
            }
            let mut marks = self.marks.lock().expect("fake");
            match ids {
                [] => marks.remove(holder),
                ids => marks.insert(holder.to_owned(), ids.iter().cloned().collect()),
            };
            Ok(())
        }

        async fn open_entry(
            &self,
            id: &str,
            holder: &str,
        ) -> Result<Vec<(String, FakeFd)>, GameDataStatus> {
            self.opens.fetch_add(1, Ordering::SeqCst);
            if one_less(&self.busy) {
                return Err(GameDataStatus::Busy);
            }
            self.mark(holder, id);
            let meanwhile = self.on_open.lock().expect("fake").take();
            if let Some(meanwhile) = meanwhile {
                meanwhile();
            }
            if let Some(status) = self.failing() {
                return Err(status);
            }
            let entries = self.entries.lock().expect("fake");
            let Some(e) = entries.iter().find(|e| e.id == id) else {
                return Err(GameDataStatus::NotFound);
            };
            if self.away.lock().expect("fake").contains(&e.id) {
                return Err(GameDataStatus::Unavailable);
            }
            Ok(e.members
                .iter()
                .map(|m| {
                    self.live.fetch_add(1, Ordering::SeqCst);
                    (
                        m.clone(),
                        FakeFd {
                            member: m.clone(),
                            live: self.live.clone(),
                        },
                    )
                })
                .collect())
        }

        async fn open_art(&self, ids: &[String]) -> Result<Vec<Cover<FakeFd>>, GameDataStatus> {
            self.art_opens.fetch_add(1, Ordering::SeqCst);
            self.art_asked.lock().expect("fake").push(ids.to_vec());
            let meanwhile = self.on_open.lock().expect("fake").take();
            if let Some(meanwhile) = meanwhile {
                meanwhile();
            }
            if let Some(status) = *self.art_fail.lock().expect("fake") {
                return Err(status);
            }
            // The whole index, entries that need a system included (GameData1's `index.get`).
            let token = |id: &String| {
                [&self.entries, &self.unlisted].into_iter().find_map(|l| {
                    let list = l.lock().expect("fake");
                    let record = list.iter().find(|e| e.id == *id)?.record();
                    record.get("art")?.text().map(str::to_owned)
                })
            };
            let answer = self.art_answer.lock().expect("fake").clone();
            let answer = answer.unwrap_or_else(|| {
                ids.iter()
                    .filter_map(|id| Some((id.clone(), token(id).filter(|t| !t.is_empty())?)))
                    .collect()
            });
            Ok(answer
                .into_iter()
                .map(|(id, token)| {
                    self.live.fetch_add(1, Ordering::SeqCst);
                    let fd = FakeFd {
                        member: format!("{id}-{token}.webp"),
                        live: self.live.clone(),
                    };
                    Cover { id, token, fd }
                })
                .collect())
        }
    }

    /// A value of a fake manager record: a string, or any other value by its signature.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum FakeValue {
        Text(String),
        Bool(bool),
        Other(&'static str),
    }

    impl RecordValue for FakeValue {
        fn signature(&self) -> String {
            match self {
                FakeValue::Text(_) => "s".to_owned(),
                FakeValue::Bool(_) => "b".to_owned(),
                FakeValue::Other(sig) => (*sig).to_owned(),
            }
        }
        fn text(&self) -> Option<&str> {
            match self {
                FakeValue::Text(s) => Some(s),
                FakeValue::Bool(_) | FakeValue::Other(_) => None,
            }
        }
        fn boolean(b: bool) -> Self {
            FakeValue::Bool(b)
        }
        fn duplicate(&self) -> Option<Self> {
            Some(self.clone())
        }
    }

    /// GameData1's manager side in memory: what it answers, and every call it was given (by
    /// method name and argument), so a test sees what the door forwarded and what it did not.
    pub struct FakeManage {
        pub entries: Mutex<Vec<Record<FakeValue>>>,
        /// (owner, record) pairs, as ListJobs answers.
        pub jobs: Mutex<Vec<(String, Record<FakeValue>)>>,
        /// The record Candidates answers 60 times.
        pub candidate: Mutex<Record<FakeValue>>,
        pub settings: Mutex<Record<FakeValue>>,
        pub locations: Mutex<Vec<Record<FakeValue>>>,
        /// The records SetSystem answers.
        pub kept: Mutex<Vec<Record<FakeValue>>>,
        pub calls: Mutex<Vec<String>>,
        /// Every call answers this status instead, when set.
        pub fail: Mutex<Option<GameDataStatus>>,
    }

    impl Default for FakeManage {
        fn default() -> Self {
            let one = |key: &str, value: FakeValue| Mutex::new([(key.to_owned(), value)].into());
            FakeManage {
                entries: Mutex::default(),
                jobs: Mutex::default(),
                candidate: one("match", FakeValue::Text("m".into())),
                settings: one("artwork", FakeValue::Other("b")),
                locations: Mutex::default(),
                kept: Mutex::default(),
                calls: Mutex::default(),
                fail: Mutex::default(),
            }
        }
    }

    impl FakeManage {
        fn call(&self, what: String) -> Result<(), GameDataStatus> {
            self.calls.lock().expect("fake").push(what);
            match *self.fail.lock().expect("fake") {
                Some(status) => Err(status),
                None => Ok(()),
            }
        }

        pub fn calls(&self) -> Vec<String> {
            self.calls.lock().expect("fake").clone()
        }
    }

    impl GameDataManage for FakeManage {
        type Value = FakeValue;

        async fn manage_list(
            &self,
            filter: &ManageFilter,
            offset: u32,
            limit: u32,
        ) -> Result<Vec<Record<FakeValue>>, GameDataStatus> {
            self.call(format!("ManageList {filter:?} {offset} {limit}"))?;
            Ok(self.entries.lock().expect("fake").clone())
        }
        async fn manage_systems(&self) -> Result<Vec<SystemCount>, GameDataStatus> {
            self.call("ManageSystems".into())?;
            Ok(vec![("snes".into(), "SNES".into(), 2, 4096)])
        }
        async fn candidates(
            &self,
            id: &str,
            query: &str,
        ) -> Result<Vec<Record<FakeValue>>, GameDataStatus> {
            self.call(format!("Candidates {id} {query}"))?;
            Ok(vec![self.candidate.lock().expect("fake").clone(); 60])
        }
        async fn fix_match(&self, id: &str, fix: &Fix) -> Result<(), GameDataStatus> {
            self.call(format!("FixMatch {id} {fix:?}"))
        }
        async fn set_system(
            &self,
            ids: &[String],
            system: &str,
        ) -> Result<Vec<Record<FakeValue>>, GameDataStatus> {
            self.call(format!("SetSystem {} {system}", ids.join(",")))?;
            Ok(self.kept.lock().expect("fake").clone())
        }
        async fn get_settings(&self) -> Result<Record<FakeValue>, GameDataStatus> {
            self.call("GetSettings".into())?;
            Ok(self.settings.lock().expect("fake").clone())
        }
        async fn set_setting(&self, setting: Setting) -> Result<(), GameDataStatus> {
            self.call(format!("SetSetting {setting:?}"))
        }
        async fn list_jobs(&self) -> Result<Vec<(String, Record<FakeValue>)>, GameDataStatus> {
            self.call("ListJobs".into())?;
            Ok(self.jobs.lock().expect("fake").clone())
        }
        async fn cancel_job(&self, id: &str, actor: &Actor) -> Result<(), GameDataStatus> {
            self.call(format!("CancelJob {id} {} {}", actor.profile, actor.admin))
        }
        async fn import_available(&self) -> Result<bool, GameDataStatus> {
            self.call("ImportAvailable".into())?;
            Ok(true)
        }
        async fn list_locations(&self) -> Result<Vec<Record<FakeValue>>, GameDataStatus> {
            self.call("ListLocations".into())?;
            Ok(self.locations.lock().expect("fake").clone())
        }
        async fn delete_artwork(&self) -> Result<(), GameDataStatus> {
            self.call("DeleteArtwork".into())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::GameDataStatus;

    /// The client knows GameData1's header statuses, each once and in its order (the one reader,
    /// `ruya_contract_test::status_drift`).
    #[test]
    fn the_client_knows_gamedata1s_statuses() {
        let xml = include_str!("../../../api/dbus/org.ruyaos.GameData1.xml");
        let known: Vec<&str> = GameDataStatus::ALL.iter().map(|s| s.as_str()).collect();
        let drift = ruya_contract_test::status_drift(xml, &known);
        assert!(drift.is_empty(), "{}", drift.join("; "));
    }

    #[test]
    fn an_unknown_status_is_failed() {
        for s in GameDataStatus::ALL {
            assert_eq!(GameDataStatus::parse(s.as_str()), s);
        }
        assert_eq!(
            GameDataStatus::parse("rate-limited"),
            GameDataStatus::Failed
        );
        assert_eq!(GameDataStatus::parse(""), GameDataStatus::Failed);
    }
}
