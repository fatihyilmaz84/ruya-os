//! Identification (ADR-048 A14 points 1, 2 and 4; RUY-1418): each system's identification table,
//! fetched once through the helper `ruya-romfetch` (`fetch.rs`) and kept, and the offline match of
//! the collection's entries against it. Nothing about the collection is sent: the request names
//! the system only.
//!
//! **The match.** An entry is identified by its primary member's sha1 alone (`Entry::primary`,
//! A10 point 6, which the import helper sets: a single file is its own primary; a cue's is its first
//! data track, a gdi's its largest data track (type 4), an m3u's its first disc's primary, so a
//! descriptor, which no dat lists the way the import wrote it, never decides). The row of that sha1
//! in its system's table ([`Table::get`]) is the match: the entry's `match` is the row's sha1 and
//! its title and region become the row's, but a title the player set (FixMatch `title`) stays
//! (`Entry::matched`). An identified entry is never matched again; the index keeps no crc32, so
//! none is used.
//!
//! **Tables** ([`Tables`]): one file per system in the service's state folder,
//! `dat-<system>.table`, the helper's encoded bytes as they arrived (`ruya_romfetch_wire::table`,
//! at most 16 MiB), written atomically 0600 after they decoded. A file is decoded again whenever it
//! is read (never trusted as parsed), then kept in memory for the run; a file that does not decode
//! is moved aside to `<name>.corrupt` (`ruya_jobs::table::StateFile`, the rebuildable-state row of
//! `services/PATTERNS.md`) and the system has no table. A table is never fetched again once kept
//! (a newer dat is a later decision).
//!
//! **When a table is fetched** ([`Identifier::pass`], one system at a time on the service's one
//! identification thread, so one fetch at a time): when a system has an unidentified entry and no
//! table, which happens at start (every such system, [`crate::collection::Shared::wake_unidentified`]),
//! when an index write adds an unidentified entry to it (an import; SetSystem filing entries under
//! it; `Shared::on_wake`), and when artwork is turned on. Never while the console-wide
//! `artwork` setting is off (A14 point 4: the service does not connect to the helper at all; a table
//! already kept still matches offline), never for a system without a dat set. A system whose fetch
//! failed as the server could not be reached or wants no more requests now is asked again with the
//! thread's next try (`worker.rs`); one whose table was refused, not before the next start.
//!
//! **Writes.** A pass takes the changes' lock (`Shared::job`: it waits for an import, a Delete, a
//! FixMatch or a SetSystem to end; theirs answer `busy` meanwhile) only after the fetch, matches under the read
//! lock and writes the matched entries in one `Shared::write`. Their ids go out in
//! `EntriesChanged`'s `changed` (the service's thread, `worker.rs`).
//!
//! **Candidates** ([`candidates`]): rows of the entry's system's table, at most
//! [`MAX_CANDIDATES`]; with no table, none.
//!
//! The thread itself, which also fetches the box art, is `worker.rs`.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};

use ruya_jobs::table::{StateFile, StateRead, Unreadable};
use ruya_romfetch_wire::table::{self, Table, MAX_TABLE_BYTES};
use ruya_seqpacket::WireError;

use crate::collection::{unidentified_systems, Candidate, IndexWrite, Shared};
use crate::fetch::{DatSource, Later};
use crate::fsio::StateStore;
use crate::index::{Change, Entry};
use crate::settings::SettingsStore;

/// The most rows one `Candidates` answer holds (Platform1's RomsManage states the same 50).
pub const MAX_CANDIDATES: usize = 50;

/// The identification tables kept in the service's state folder (module docs).
pub struct Tables {
    state: PathBuf,
    loaded: RwLock<HashMap<String, Arc<Table>>>,
}

impl Tables {
    /// The tables of the state folder `state` (none read yet).
    pub fn in_state(state: &Path) -> Tables {
        Tables {
            state: state.to_owned(),
            loaded: RwLock::new(HashMap::new()),
        }
    }

    /// The file of `system`'s table, in the state folder.
    pub fn file_name(system: &str) -> String {
        format!("dat-{system}.table")
    }

    fn file(&self, system: &str) -> StateFile {
        StateFile::new(
            self.state.join(Tables::file_name(system)),
            MAX_TABLE_BYTES as u64,
            "ruya-gamedata: identification table",
        )
    }

    /// The table of `system`: the one kept in memory, else its file decoded again (an absent or
    /// damaged file, or an id outside the system-id grammar: none). No lock is held while the file
    /// is read.
    pub fn get(&self, system: &str) -> Option<Arc<Table>> {
        if let Some(t) = self.loaded.read().ok()?.get(system) {
            return Some(Arc::clone(t));
        }
        if !ruya_ids::valid_system_id(system) {
            return None;
        }
        let read = self
            .file(system)
            .load(|bytes| table::decode(bytes).map_err(|e| Unreadable::Corrupt(e.to_string())));
        match read {
            StateRead::Parsed(t) => Some(self.keep(system, t)),
            StateRead::Absent | StateRead::Quarantined | StateRead::LeftAlone => None,
        }
    }

    /// Keep the encoded table `bytes` of `system` as the helper sent them: decoded first (a table
    /// off a rule is refused whole and nothing is written), then written (atomically, 0600) and
    /// kept in memory. A write that fails keeps it in memory for this run (logged).
    pub fn store(&self, system: &str, bytes: &[u8]) -> Result<Arc<Table>, WireError> {
        let decoded = table::decode(bytes)?;
        if let Err(e) = self.file(system).save(bytes) {
            eprintln!(
                "ruya-gamedata: identification: {system}: the table is not written ({e}); kept for this run"
            );
        }
        Ok(self.keep(system, decoded))
    }

    fn keep(&self, system: &str, t: Table) -> Arc<Table> {
        let t = Arc::new(t);
        if let Ok(mut loaded) = self.loaded.write() {
            loaded.insert(system.to_owned(), Arc::clone(&t));
        }
        t
    }
}

/// The unidentified entries of `system` that `table` identifies, matched (`Entry::matched`): the
/// row of each one's primary member's sha1.
pub fn identify(
    entries: &[Entry],
    systems: &ruya_systems::Systems,
    system: &str,
    table: &Table,
) -> Vec<Entry> {
    entries
        .iter()
        .filter(|e| e.system == system && !e.identified())
        .filter_map(|e| {
            let row = table.get(&e.primary().sha1)?;
            e.matched(row, systems)
                .inspect_err(|why| {
                    eprintln!("ruya-gamedata: identification: {}: {why}", e.id);
                })
                .ok()
        })
        .collect()
}

/// The lowercase words of `text` (runs of letters and digits); with `bare`, what is inside `()`
/// and `[]` is left out (a file name's region and dump flags).
fn words(text: &str, bare: bool) -> Vec<String> {
    let mut out = Vec::new();
    let mut word = String::new();
    let mut depth = 0usize;
    for c in text.chars() {
        match c {
            '(' | '[' if bare => depth += 1,
            ')' | ']' if bare => depth = depth.saturating_sub(1),
            c if c.is_alphanumeric() && depth == 0 => {
                word.extend(c.to_lowercase());
                continue;
            }
            _ => {}
        }
        if !word.is_empty() {
            out.push(std::mem::take(&mut word));
        }
    }
    if !word.is_empty() {
        out.push(word);
    }
    out
}

/// What `entry` could be (`Candidates`), from its system's `table` (none: no candidate), at most
/// [`MAX_CANDIDATES`], in the table's order: the rows whose title holds every word of `query`
/// (letters and digits, case ignored). An empty query asks for the best guesses: the row of the
/// entry's primary sha1 first, when there is one, then the rows whose title holds every word of
/// the entry's title outside `()` and `[]`.
pub fn candidates(entry: &Entry, table: Option<&Table>, query: &str) -> Vec<Candidate> {
    let Some(table) = table else {
        return Vec::new();
    };
    let candidate = |row: &table::Row| Candidate {
        match_id: row.sha1.clone(),
        title: row.title.clone(),
        system: entry.system.clone(),
        region: Some(row.region.clone()).filter(|r| !r.is_empty()),
    };
    let (want, exact) = if query.is_empty() {
        (words(&entry.title, true), table.get(&entry.primary().sha1))
    } else {
        (words(query, false), None)
    };
    let mut found: Vec<Candidate> = exact.into_iter().map(candidate).collect();
    if want.is_empty() {
        return found;
    }
    let skip = exact.map(|r| r.sha1.as_str());
    found.extend(
        table
            .rows()
            .iter()
            .filter(|r| Some(r.sha1.as_str()) != skip)
            .filter(|r| {
                let title = r.title.to_lowercase();
                want.iter().all(|w| title.contains(w.as_str()))
            })
            .take(MAX_CANDIDATES - found.len())
            .map(candidate),
    );
    found
}

/// The service's identification: one system's pass at a time (module docs).
pub struct Identifier<D: DatSource> {
    shared: Arc<Shared>,
    tables: Arc<Tables>,
    settings: Arc<SettingsStore>,
    source: D,
    /// The systems whose table was refused in this run: not asked again.
    failed: HashSet<String>,
    asked: Option<Asked>,
}

/// What the request for a table got ([`Identifier::take_asked`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Asked {
    /// The table.
    Answered,
    /// No answer now: asked again later.
    Later(Later),
    /// Nothing usable: not asked again until the next start.
    Failed,
}

impl<D: DatSource> Identifier<D> {
    pub fn new(
        shared: Arc<Shared>,
        tables: Arc<Tables>,
        settings: Arc<SettingsStore>,
        source: D,
    ) -> Identifier<D> {
        Identifier {
            shared,
            tables,
            settings,
            source,
            failed: HashSet::new(),
            asked: None,
        }
    }

    /// Every system whose pass would ask the server for its table: it has an unidentified entry and
    /// no table, and the rules let it (module docs).
    pub fn wanted(&self) -> Vec<String> {
        if !self.settings.get().is_ok_and(|s| s.artwork) {
            return Vec::new();
        }
        let mut systems = {
            let Ok(c) = self.shared.read() else {
                return Vec::new();
            };
            let Ok(index) = c.index() else {
                return Vec::new();
            };
            let mut systems = unidentified_systems(index.all().iter());
            systems.retain(|id| c.systems_file().get(id).is_some_and(|s| s.dat.is_some()));
            systems
        };
        // A table may be read from its file here: no lock is held.
        systems.retain(|id| !self.failed.contains(id) && self.tables.get(id).is_none());
        systems
    }

    /// What the last pass's request for a table got; `None` when it made none.
    pub fn take_asked(&mut self) -> Option<Asked> {
        self.asked.take()
    }

    /// The helper, which the pictures are asked from too (`worker.rs`).
    pub fn source(&mut self) -> &mut D {
        &mut self.source
    }

    /// The table of `system`, fetched when there is none and the rules let it (module docs); `None`
    /// when there is none now.
    fn table(&mut self, system: &ruya_systems::System) -> Option<Arc<Table>> {
        if let Some(t) = self.tables.get(&system.id) {
            return Some(t);
        }
        let id = system.id.as_str();
        // A settings store that cannot be read is off: nothing is fetched.
        if !self.settings.get().is_ok_and(|s| s.artwork) {
            eprintln!(
                "ruya-gamedata: identification: {id}: no table, and artwork is off: nothing fetched"
            );
            return None;
        }
        if system.dat.is_none() || self.failed.contains(id) {
            return None;
        }
        let kept = match self.source.dat(system) {
            Ok(bytes) => self
                .tables
                .store(id, &bytes)
                .map_err(|e| format!("the helper's table is refused ({e})")),
            Err(e) => {
                if let Some(later) = e.later() {
                    eprintln!(
                        "ruya-gamedata: identification: {id}: no table ({e}); asked again later"
                    );
                    self.asked = Some(Asked::Later(later));
                    return None;
                }
                Err(format!("no table ({e})"))
            }
        };
        match kept {
            Ok(t) => {
                eprintln!(
                    "ruya-gamedata: identification: {id}: table of {} rows",
                    t.len()
                );
                self.asked = Some(Asked::Answered);
                Some(t)
            }
            Err(why) => {
                eprintln!(
                    "ruya-gamedata: identification: {id}: {why}; not asked again until the next start"
                );
                self.failed.insert(id.to_owned());
                self.asked = Some(Asked::Failed);
                None
            }
        }
    }

    /// Identify `system`'s unidentified entries (module docs): the ids of the entries it matched,
    /// written through `store` (none when nothing matched or the write failed, logged).
    pub fn pass(&mut self, system: &str, store: &mut dyn StateStore) -> Vec<String> {
        let found = self.shared.read().ok().and_then(|c| {
            let wanted = c
                .index()
                .ok()?
                .all()
                .iter()
                .any(|e| e.system == system && !e.identified());
            let system = c.systems_file().get(system).cloned();
            wanted.then_some(system).flatten()
        });
        let Some(sys) = found else {
            return Vec::new();
        };
        let Some(table) = self.table(&sys) else {
            return Vec::new();
        };
        let Ok(_job) = self.shared.job() else {
            return Vec::new();
        };
        let matched = match self.shared.read() {
            Ok(c) => match c.index() {
                Ok(index) => identify(index.all(), c.systems_file(), system, &table),
                Err(_) => return Vec::new(),
            },
            Err(_) => return Vec::new(),
        };
        if matched.is_empty() {
            return Vec::new();
        }
        let ids: Vec<String> = matched.iter().map(|e| e.id.clone()).collect();
        let change = Change {
            replaced: matched,
            ..Change::default()
        };
        match self.shared.write(change, store) {
            IndexWrite::Written => {
                eprintln!(
                    "ruya-gamedata: identification: {system}: {} entries identified",
                    ids.len()
                );
                ids
            }
            IndexWrite::NotWritten(why) | IndexWrite::Unknown(why) => {
                eprintln!("ruya-gamedata: identification: {system}: {why}");
                Vec::new()
            }
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::changes::ChangedIds;
    use crate::collection::{Collection, Work};
    use crate::covers::Covers;
    use crate::fetch::{ArtSource, FetchError};
    use crate::index::Index;
    use crate::settings::{Setting, SettingsFile};
    use crate::testsupport::{changed, ok, World};
    use crate::worker::tests::FakeTime;
    use crate::worker::{Draw, Worker};
    use ruya_romfetch_wire::reply::Refusal;
    use ruya_romfetch_wire::request::ArtKind;
    use ruya_romfetch_wire::table::Row;
    use ruya_systems::{System, Systems};
    use std::sync::mpsc::Receiver;
    use std::sync::Mutex;

    /// nes (no-intro, the extension nes), psx (redump: cue sets are filed by their bin tracks), dc
    /// (redump, its gdi sets named by their descriptor, A26 point 1) and chip8 (no dat set).
    pub(crate) fn systems() -> Systems {
        Systems::parse(
            "[[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\nextensions = [\"nes\"]\ndat = \"no-intro\"\n\
             [[system]]\nid = \"psx\"\nname = \"P\"\nlibretro = \"L\"\nextensions = [\"bin\"]\ndat = \"redump\"\n\
             [[system]]\nid = \"dc\"\nname = \"D\"\nlibretro = \"L\"\nextensions = [\"gdi\"]\ndat = \"redump\"\n\
             [[system]]\nid = \"chip8\"\nname = \"C\"\nlibretro = \"L\"\nextensions = [\"ch8\"]\n",
        )
        .unwrap()
    }

    pub(crate) fn sha1_of(bytes: &[u8]) -> String {
        use sha1::{Digest, Sha1};
        Sha1::digest(bytes)
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect()
    }

    pub(crate) fn row(bytes: &[u8], title: &str, region: &str) -> Row {
        Row {
            sha1: sha1_of(bytes),
            crc32: None,
            title: title.into(),
            region: region.into(),
            serial: String::new(),
        }
    }

    pub(crate) fn encode(rows: &[Row]) -> Vec<u8> {
        let mut t = Table::new();
        for r in rows {
            t.insert(r.clone()).unwrap();
        }
        table::encode(&t)
    }

    /// The helper: per system the table bytes it answers (else `unreachable`, or `dat_error` for
    /// every table), per title the picture
    /// it answers (a WebP of the title's bytes, else `not-found`, or `art_error` for every one);
    /// every call recorded in order, `dat <system>`, `art <system> <title>` and `close` (the
    /// pictures' connection). `during` runs inside each request and
    /// is told how many of its kind were made (a wake sent mid-run); `unreachable` says so of each
    /// picture's. A snap's title is `snap <title>` everywhere here, a title picture's `title <title>`.
    /// `gate`, when set, makes each cover's fetch tell `started` and wait for a message on it (a
    /// fetch blocked mid-download).
    #[derive(Default)]
    pub(crate) struct FakeSource {
        pub(crate) dats: HashMap<String, Vec<u8>>,
        pub(crate) covers: HashMap<String, Vec<u8>>,
        pub(crate) art_error: Option<Refusal>,
        pub(crate) dat_error: Option<Refusal>,
        pub(crate) unreachable: Option<Box<dyn Fn(usize) -> bool + Send + Sync>>,
        /// The helper's socket fails.
        pub(crate) no_helper: bool,
        /// The title whose request the helper dies of: its connection ends without an answer.
        pub(crate) lost: Option<String>,
        /// The titles and the systems the server always refuses for now (`try-later`).
        pub(crate) bad: Vec<String>,
        pub(crate) calls: Mutex<Vec<String>>,
        pub(crate) during: Option<Box<dyn Fn(usize) + Send + Sync>>,
        pub(crate) gate: Option<Gate>,
    }

    /// A blocking fake's two channels: it says it started, then waits to be let go.
    pub(crate) struct Gate {
        pub(crate) started: Mutex<std::sync::mpsc::Sender<()>>,
        pub(crate) go: Mutex<Receiver<()>>,
    }

    impl DatSource for &FakeSource {
        fn dat(&mut self, system: &System) -> Result<Vec<u8>, FetchError> {
            self.ask("dat ", &system.id);
            if self.no_helper {
                return Err(FetchError::Io(std::io::ErrorKind::TimedOut.into()));
            }
            if self.bad.contains(&system.id) {
                return Err(FetchError::Refused(Refusal::TryLater));
            }
            if let Some(r) = self.dat_error {
                return Err(FetchError::Refused(r));
            }
            self.dats
                .get(&system.id)
                .cloned()
                .ok_or(FetchError::Refused(Refusal::Unreachable))
        }
    }

    impl ArtSource for &FakeSource {
        fn picture(
            &mut self,
            system: &System,
            kind: ArtKind,
            title: &str,
        ) -> Result<Vec<u8>, FetchError> {
            let title = &match kind {
                ArtKind::Boxart => title.to_owned(),
                kind => format!("{} {title}", kind.as_str()),
            };
            let n = self.ask("art ", &format!("{} {title}", system.id));
            if let Some(gate) = &self.gate {
                gate.started.lock().unwrap().send(()).unwrap();
                gate.go.lock().unwrap().recv().unwrap();
            }
            if self.bad.iter().any(|bad| bad == title) {
                return Err(FetchError::Refused(Refusal::TryLater));
            }
            if self.no_helper {
                return Err(FetchError::Io(std::io::ErrorKind::TimedOut.into()));
            }
            if self.unreachable.as_ref().is_some_and(|u| u(n)) {
                return Err(FetchError::Refused(Refusal::Unreachable));
            }
            if let Some(r) = self.art_error {
                return Err(FetchError::Refused(r));
            }
            if self.lost.as_ref() == Some(title) {
                return Err(FetchError::Ended);
            }
            self.covers
                .get(title)
                .cloned()
                .ok_or(FetchError::Refused(Refusal::NotFound))
        }

        fn close(&mut self) {
            self.calls.lock().unwrap().push("close".to_owned());
        }
    }

    impl FakeSource {
        /// Record the request `verb` `what`: how many of its kind were made.
        fn ask(&self, verb: &str, what: &str) -> usize {
            let n = {
                let mut calls = self.calls.lock().unwrap();
                calls.push(format!("{verb}{what}"));
                calls.iter().filter(|c| c.starts_with(verb)).count()
            };
            if let Some(during) = &self.during {
                during(n);
            }
            n
        }

        /// The requests, without the closes.
        pub(crate) fn calls(&self) -> Vec<String> {
            let mut calls = self.all_calls();
            calls.retain(|c| c != "close");
            calls
        }

        pub(crate) fn all_calls(&self) -> Vec<String> {
            self.calls.lock().unwrap().clone()
        }

        /// The `art ...` calls only.
        pub(crate) fn art_calls(&self) -> Vec<String> {
            self.calls()
                .into_iter()
                .filter(|c| c.starts_with("art "))
                .collect()
        }
    }

    /// A world of the systems above with its collection shared, the tables, the settings and the
    /// missed covers in its state folder, the world's art store, and a wake that records what it
    /// is told.
    pub(crate) struct Ident {
        pub(crate) w: World,
        pub(crate) shared: Arc<Shared>,
        pub(crate) tables: Arc<Tables>,
        pub(crate) settings: Arc<SettingsStore>,
        pub(crate) missed: Arc<crate::missed::Missed>,
        pub(crate) woken: Arc<Mutex<Vec<Work>>>,
        /// What the covers wrote to the journal.
        pub(crate) log: Arc<Mutex<Vec<String>>>,
        /// The token bytes drawn so far (each draw is the next count).
        draws: Arc<Mutex<u8>>,
        /// The worker's channel and clock.
        pub(crate) time: FakeTime,
        /// Which request is drawn after a failure: the first by the order, as if none was.
        pub(crate) draw: Arc<Mutex<Draw>>,
    }

    impl Ident {
        pub(crate) fn new() -> Ident {
            let w = World::with_systems(systems());
            let shared = Arc::clone(&w.collection);
            let woken = Arc::new(Mutex::new(Vec::new()));
            let told = Arc::clone(&woken);
            shared.on_wake(Box::new(move |s| told.lock().unwrap().push(s)));
            Ident {
                tables: Arc::new(Tables::in_state(w.state.path())),
                settings: Arc::new(SettingsStore::load(SettingsFile::in_state(w.state.path()))),
                missed: Arc::new(crate::missed::Missed::load(w.state.path())),
                shared,
                woken,
                log: Arc::new(Mutex::new(Vec::new())),
                draws: Arc::new(Mutex::new(0)),
                time: FakeTime::new(),
                draw: Arc::new(Mutex::new(Box::new(|_| 0))),
                w,
            }
        }

        /// The cover fetch of this world: token bytes 1, 2, 3, ... and a captured journal.
        pub(crate) fn covers(&self) -> Covers {
            let (draws, log) = (Arc::clone(&self.draws), Arc::clone(&self.log));
            Covers::new(
                Arc::clone(&self.shared),
                Arc::clone(&self.tables),
                Arc::clone(&self.settings),
                Arc::clone(&self.w.art),
                Arc::clone(&self.missed),
            )
            .with(
                Box::new(move || {
                    let mut n = draws.lock().unwrap();
                    *n += 1;
                    Ok([*n; ruya_ids::ART_TOKEN_BYTES])
                }),
                Box::new(move |line| log.lock().unwrap().push(line.to_owned())),
            )
        }

        pub(crate) fn identifier<'a>(&self, source: &'a FakeSource) -> Identifier<&'a FakeSource> {
            Identifier::new(
                Arc::clone(&self.shared),
                Arc::clone(&self.tables),
                Arc::clone(&self.settings),
                source,
            )
        }

        /// Run the identification thread over `work` (and what is sent to `time`) until nothing
        /// is left to do; what it announced.
        pub(crate) fn run(&self, source: &FakeSource, work: Vec<Work>) -> Vec<ChangedIds> {
            self.run_with(self.covers(), source, work)
        }

        pub(crate) fn run_with(
            &self,
            covers: Covers,
            source: &FakeSource,
            work: Vec<Work>,
        ) -> Vec<ChangedIds> {
            work.into_iter().for_each(|w| self.time.send(w));
            self.time.start();
            let announced = Mutex::new(Vec::new());
            let draw = Arc::clone(&self.draw);
            Worker::new(self.identifier(source), covers, self.time.clone())
                .with_draw(Box::new(move |n| (draw.lock().unwrap())(n)))
                .run(self.w.state.path(), |c| announced.lock().unwrap().push(c));
            announced.into_inner().unwrap()
        }

        pub(crate) fn import(&mut self, entries: &[crate::mover::StagedEntry]) -> Vec<String> {
            ok(&self.w.run(entries).unwrap())
        }

        /// The server has no picture behind the entries `ids`, as was found out before: their covers
        /// alone are asked.
        pub(crate) fn no_behind(&self, ids: &[String]) {
            for id in ids {
                let e = self.entry(id);
                for kind in [ArtKind::Snap, ArtKind::Title] {
                    self.missed.insert(&e.system, &e.primary().sha1, kind);
                }
            }
        }

        /// One NES entry imported, with no picture behind it, and a helper whose NES table knows it as "A (USA)".
        pub(crate) fn one_known_nes_entry(&mut self) -> (Vec<String>, FakeSource) {
            let staged = self.w.stage.entry(0, &[("a.nes", b"nes a")]);
            let ids = self.import(&[staged]);
            self.no_behind(&ids);
            let source = FakeSource {
                dats: HashMap::from([("nes".into(), encode(&[row(b"nes a", "A (USA)", "USA")]))]),
                ..FakeSource::default()
            };
            (ids, source)
        }

        pub(crate) fn entry(&self, id: &str) -> Entry {
            let c = self.shared.read().unwrap();
            c.index().unwrap().get(id).unwrap().clone()
        }

        /// The systems the wake was told (the `Work::Systems` messages), taken.
        pub(crate) fn woken(&self) -> Vec<Vec<String>> {
            self.take_work()
                .into_iter()
                .filter_map(|w| match w {
                    Work::Systems(s) => Some(s),
                    _ => None,
                })
                .collect()
        }

        /// Every message the wake was told, taken.
        pub(crate) fn take_work(&self) -> Vec<Work> {
            std::mem::take(&mut *self.woken.lock().unwrap())
        }
    }

    /// Criterion: a known single file identifies (title and region set, `match` its sha1, written
    /// to the index file); an unknown one stays unidentified; the import told the wake its system.
    #[test]
    fn a_known_single_file_identifies_and_an_unknown_one_stays_unidentified() {
        let mut t = Ident::new();
        let known = t.w.stage.entry(0, &[("smb.nes", b"super game")]);
        let unknown = t.w.stage.entry(0, &[("homebrew.nes", b"my own game")]);
        let ids = t.import(&[known, unknown]);
        assert_eq!(t.woken(), [vec!["nes".to_owned()]], "the import woke nes");
        let source = FakeSource {
            dats: HashMap::from([(
                "nes".into(),
                encode(&[row(b"super game", "Super Game (World)", "World")]),
            )]),
            ..FakeSource::default()
        };
        let changed = t.identifier(&source).pass("nes", &mut t.w.store);
        assert_eq!(changed, [ids[0].clone()]);
        assert_eq!(source.calls(), ["dat nes"], "one fetch");
        let e = t.entry(&ids[0]);
        assert_eq!(
            (e.title.as_str(), e.region.as_deref(), e.match_id()),
            (
                "Super Game (World)",
                Some("World"),
                sha1_of(b"super game").as_str()
            )
        );
        assert!(
            !t.entry(&ids[1]).identified(),
            "an unknown sha1 stays unidentified"
        );
        assert_eq!(t.entry(&ids[1]).title, "homebrew");
        // Written: a restarted service reads the match back.
        let back = Index::read(t.w.state.path(), &systems()).unwrap().0;
        assert_eq!(back.get(&ids[0]), Some(&e));
        assert!(t.woken().is_empty(), "an identified entry wakes nothing");
        // The table is kept: a second pass fetches nothing.
        assert!(t.identifier(&source).pass("nes", &mut t.w.store).is_empty());
        assert_eq!(source.calls(), ["dat nes"]);
    }

    /// Criterion: a cue/bin, a gdi and an m3u set identify through their primary member (the import
    /// helper's: a cue's or a gdi's largest data track, the first disc's primary), never through the
    /// descriptor or another member.
    #[test]
    fn multi_disc_and_multi_track_sets_identify_through_their_primary() {
        let mut t = Ident::new();
        let cue = t.w.stage.entry(
            1,
            &[
                ("Game.cue", b"FILE \"Game (Track 1).bin\" BINARY"),
                ("Game (Track 1).bin", b"psx data track"),
                ("Game (Track 2).bin", b"psx audio track"),
            ],
        );
        let mut m3u = t.w.stage.entry(
            2,
            &[
                ("Saga.m3u", b"Saga (Disc 1).cue\nSaga (Disc 2).cue\n"),
                ("Saga (Disc 1).cue", b"FILE \"Saga (Disc 1).bin\" BINARY"),
                ("Saga (Disc 1).bin", b"saga disc one"),
                ("Saga (Disc 2).cue", b"FILE \"Saga (Disc 2).bin\" BINARY"),
                ("Saga (Disc 2).bin", b"saga disc two"),
            ],
        );
        // The helper's count (RUY-1590: the title drops "(Disc 1)" because the set holds two).
        m3u.discs = 2;
        // The table knows only a non-primary member of this one: it stays unidentified.
        let other = t.w.stage.entry(
            1,
            &[
                ("Other.cue", b"FILE \"Other (Track 1).bin\" BINARY"),
                ("Other (Track 1).bin", b"other data track"),
                ("Other (Track 2).bin", b"other audio track"),
            ],
        );
        let gdi = t.w.stage.entry(
            3,
            &[
                ("Dream.gdi", b"3\n1 0 4 2352 track01.bin 0\n"),
                ("track01.bin", b"dc low density data"),
                ("track02.raw", b"dc audio"),
                ("track03.bin", b"dc high density data"),
            ],
        );
        let ids = t.import(&[cue, m3u, other, gdi]);
        let psx = encode(&[
            row(b"psx data track", "Game (USA)", "USA"),
            row(b"saga disc one", "Saga (Europe) (Disc 1)", "Europe"),
            row(b"saga disc two", "Saga (Europe) (Disc 2)", "Europe"),
            row(b"other audio track", "Other (Japan) (Track 2)", "Japan"),
            row(
                b"FILE \"Other (Track 1).bin\" BINARY",
                "Other (Japan)",
                "Japan",
            ),
        ]);
        let dc = encode(&[
            row(b"dc low density data", "Dream (Japan) (Track 1)", "Japan"),
            row(b"dc high density data", "Dream (Japan)", "Japan"),
        ]);
        let source = FakeSource {
            dats: HashMap::from([("psx".into(), psx), ("dc".into(), dc)]),
            ..FakeSource::default()
        };
        let mut ident = t.identifier(&source);
        let mut changed = ident.pass("psx", &mut t.w.store);
        changed.sort();
        let mut want = vec![ids[0].clone(), ids[1].clone()];
        want.sort();
        assert_eq!(changed, want);
        assert_eq!(ident.pass("dc", &mut t.w.store), [ids[3].clone()]);
        assert_eq!(t.entry(&ids[0]).title, "Game (USA)");
        assert_eq!(
            t.entry(&ids[1]).title,
            "Saga (Europe)",
            "the set is the whole game: no (Disc 1)"
        );
        assert_eq!(t.entry(&ids[1]).match_id(), sha1_of(b"saga disc one"));
        assert_eq!(t.entry(&ids[3]).title, "Dream (Japan)");
        assert!(
            !t.entry(&ids[2]).identified(),
            "a descriptor or a second track never decides"
        );
    }

    /// Criterion: with artwork off nothing is fetched (no connection: zero calls); a table kept
    /// before still matches offline; turning artwork on fetches then.
    #[test]
    fn artwork_off_fetches_nothing() {
        let mut t = Ident::new();
        t.settings.set(Setting::Artwork(false)).unwrap();
        let (ids, source) = t.one_known_nes_entry();
        let mut ident = t.identifier(&source);
        assert!(ident.pass("nes", &mut t.w.store).is_empty());
        assert!(source.calls().is_empty(), "artwork off: no fetch at all");
        assert!(!t.w.state.path().join(Tables::file_name("nes")).exists());
        // A kept table matches without a fetch, artwork off or not.
        t.tables
            .store("psx", &encode(&[row(b"psx a", "P (USA)", "USA")]))
            .unwrap();
        let staged = t.w.stage.entry(0, &[("p.bin", b"psx a")]);
        let psx = t.import(&[staged]);
        assert_eq!(ident.pass("psx", &mut t.w.store), psx);
        assert!(source.calls().is_empty());
        // On again: the next pass fetches.
        t.settings.set(Setting::Artwork(true)).unwrap();
        assert_eq!(ident.pass("nes", &mut t.w.store), ids);
        assert_eq!(source.calls(), ["dat nes"]);
    }

    /// A refused table is remembered for the run: no retry loop. One whose server could not be
    /// reached (nes here) is asked by each pass and stays wanted: the thread's queue decides when
    /// that is (`worker.rs`). A system without a dat set, or without an unidentified entry, is never
    /// fetched.
    #[test]
    fn a_failed_fetch_is_not_retried_and_nothing_is_fetched_without_need() {
        let mut t = Ident::new();
        let staged = [
            t.w.stage.entry(0, &[("a.nes", b"nes a")]),
            t.w.stage.entry(0, &[("c.ch8", b"chip")]),
            t.w.stage.entry(0, &[("p.bin", b"psx a")]),
        ];
        t.import(&staged);
        let source = FakeSource {
            dats: HashMap::from([("psx".into(), b"RFTB garbage".to_vec())]),
            ..FakeSource::default()
        };
        let mut ident = t.identifier(&source);
        for _ in 0..3 {
            assert!(ident.pass("nes", &mut t.w.store).is_empty());
            assert!(ident.pass("psx", &mut t.w.store).is_empty());
            assert!(ident.pass("chip8", &mut t.w.store).is_empty());
            assert!(ident.pass("dc", &mut t.w.store).is_empty(), "no entry");
        }
        let nes = "dat nes";
        assert_eq!(source.calls(), [nes, "dat psx", nes, nes]);
        assert_eq!(ident.wanted(), ["nes"]);
        assert!(
            !t.w.state.path().join(Tables::file_name("psx")).exists(),
            "a refused table is not kept"
        );
    }

    /// Criterion: a hostile or oversized table is refused whole by the decoder: nothing is kept or
    /// written, no entry matches.
    #[test]
    fn a_hostile_or_oversized_table_is_refused() {
        let dir = tempfile::tempdir().unwrap();
        let tables = Tables::in_state(dir.path());
        let good = encode(&[row(b"x", "X", "")]);
        let mut twice = good.clone();
        twice[5] = 2; // two rows announced, one follows
        let mut control = good.clone();
        let at = 9 + 40 + 5 + 2; // the first byte of the first row's title
        control[at] = 0x07;
        let mut row_cap = good.clone();
        row_cap[5..9].copy_from_slice(&(table::MAX_ENTRIES as u32 + 1).to_le_bytes());
        for (bytes, why) in [
            (twice, "cut short"),
            (control, "title"),
            (row_cap, "row cap"),
            (vec![0; MAX_TABLE_BYTES + 1], "byte cap"),
            (b"\x89PNG\r\n\x1a\n".to_vec(), "not a table"),
        ] {
            let e = tables.store("nes", &bytes).unwrap_err();
            assert!(e.0.contains(why), "{e}: want {why}");
            assert!(tables.get("nes").is_none());
            assert!(!dir.path().join(Tables::file_name("nes")).exists());
        }
        assert_eq!(tables.store("nes", &good).unwrap().len(), 1);
    }

    /// A kept table is decoded again from its file by a new run; a damaged file is moved aside and
    /// the system has no table; an id outside the grammar names no file.
    #[test]
    fn a_kept_table_is_decoded_again_and_a_damaged_one_moved_aside() {
        let dir = tempfile::tempdir().unwrap();
        let bytes = encode(&[row(b"x", "X (USA)", "USA")]);
        Tables::in_state(dir.path()).store("nes", &bytes).unwrap();
        let file = dir.path().join(Tables::file_name("nes"));
        assert_eq!(std::fs::read(&file).unwrap(), bytes, "the helper's bytes");
        let again = Tables::in_state(dir.path());
        assert_eq!(again.get("nes").unwrap().rows()[0].title, "X (USA)");
        let mut bad = bytes.clone();
        bad[4] = 9;
        std::fs::write(&file, &bad).unwrap();
        assert!(Tables::in_state(dir.path()).get("nes").is_none());
        assert!(!file.exists());
        assert!(dir.path().join("dat-nes.table.corrupt").exists());
        for id in ["", "../nes", "NES"] {
            assert!(Tables::in_state(dir.path()).get(id).is_none(), "{id}");
        }
    }

    fn entry_with(title: &str, primary: &[u8]) -> Entry {
        Entry::new(
            crate::index::tests::id(1),
            "nes".into(),
            title.into(),
            crate::index::Shape::SINGLE,
            vec![crate::index::Member {
                name: "g.nes".into(),
                size: 1,
                sha1: sha1_of(primary),
            }],
            0,
            &systems(),
        )
        .unwrap()
    }

    /// Criterion: Candidates carries `match` (the row's sha1). With no query the exact row comes
    /// first, then the rows of the title's words outside brackets; a query matches words, case
    /// ignored; at most 50; no table, no candidate.
    #[test]
    fn candidates_carry_the_rows_match() {
        let mut rows = vec![
            row(b"other", "Super Game (Japan)", "Japan"),
            row(b"mine", "Super Game (USA)", "USA"),
            row(b"third", "Another Game (Europe)", ""),
        ];
        for n in 0..60 {
            rows.push(row(
                format!("many {n}").as_bytes(),
                &format!("Many {n}"),
                "USA",
            ));
        }
        let t = table::decode(&encode(&rows)).unwrap();
        let e = entry_with("super game (usa) [!]", b"mine");
        let found = candidates(&e, Some(&t), "");
        let titles: Vec<&str> = found.iter().map(|c| c.title.as_str()).collect();
        assert_eq!(titles, ["Super Game (USA)", "Super Game (Japan)"]);
        assert_eq!(found[0].match_id, sha1_of(b"mine"));
        assert_eq!(
            (found[0].system.as_str(), found[0].region.as_deref()),
            ("nes", Some("USA"))
        );
        let found = candidates(&e, Some(&t), "ANOTHER");
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].region, None, "a row without a region");
        assert_eq!(candidates(&e, Some(&t), "many").len(), MAX_CANDIDATES);
        assert!(candidates(&e, Some(&t), "!!").is_empty(), "no word, no row");
        assert!(candidates(&e, None, "").is_empty());
        // Only the exact row when the title has no word outside brackets.
        let bare = entry_with("(USA)", b"mine");
        assert_eq!(candidates(&bare, Some(&t), "").len(), 1);
    }

    /// The thread: several waiting wakes are one batch, each system passed once; a pass's matches
    /// are announced; it ends when the senders are gone.
    #[test]
    fn the_thread_passes_each_woken_system_once_and_announces_its_matches() {
        let mut t = Ident::new();
        let (ids, source) = t.one_known_nes_entry();
        let announced = t.run(
            &source,
            vec![
                Work::Systems(vec!["nes".to_owned()]),
                Work::Systems(vec!["nes".to_owned(), "psx".to_owned()]),
            ],
        );
        assert_eq!(announced, [changed(&ids)]);
        // The match's cover is asked next (it has none: not-found, nothing more announced).
        assert_eq!(source.calls(), ["dat nes", "art nes A (USA)"]);
    }

    /// The wake: the start wakes every system with an unidentified entry; an identified entry or
    /// one that needs a system wakes nothing.
    #[test]
    fn the_start_wakes_every_system_with_an_unidentified_entry() {
        let t = Ident::new();
        let s = systems();
        let e = |n: u8, system: &str, sha: &str| {
            Entry::new(
                crate::index::tests::id(n),
                system.into(),
                "T".into(),
                crate::index::Shape::SINGLE,
                vec![crate::index::Member {
                    name: "m".into(),
                    size: 1,
                    sha1: sha.into(),
                }],
                0,
                &s,
            )
            .unwrap()
        };
        let known = row(b"k", "K", "");
        let shared = Shared::new(Collection::new(s.clone(), Ok(Index::default())));
        let woken = Arc::new(Mutex::new(Vec::new()));
        let told = Arc::clone(&woken);
        shared.on_wake(Box::new(move |x| told.lock().unwrap().push(x)));
        let entries = vec![
            e(1, "psx", &sha1_of(b"p")),
            e(2, "nes", &known.sha1).matched(&known, &s).unwrap(),
            e(3, "", &sha1_of(b"n")),
            e(4, "psx", &sha1_of(b"q")),
        ];
        let wrote = shared.write(
            Change {
                added: entries,
                ..Change::default()
            },
            &mut crate::fsio::StateDir::open(t.w.state.path()).unwrap(),
        );
        assert_eq!(wrote, IndexWrite::Written);
        shared.wake_unidentified();
        assert_eq!(
            woken.lock().unwrap().clone(),
            [
                Work::Systems(vec!["psx".to_owned()]),
                Work::Systems(vec!["psx".to_owned()])
            ],
            "the write, then the start: psx once each"
        );
    }
}
