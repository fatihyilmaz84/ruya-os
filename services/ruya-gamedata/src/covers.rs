//! The box art fetch (ADR-048 A14 points 3 and 4, RUY-1797): one identified entry's cover at a
//! time, on the identification thread (`ident.rs`'s `Identifier::run`, ADR-056), through the ROM
//! fetch helper (`fetch.rs`, an [`ArtSource`]), stored by the art store (`art.rs`).
//!
//! **What is fetched** ([`Covers::fetch`]): only an identified entry (`Entry::identified`, a
//! system of its own) that has no art and whose (system, match) is not a remembered miss; only its
//! box art (`ArtKind::Boxart`, v1); asked by the matched row's **raw dat title**, read from the
//! system's kept table (`Tables::get`, then `Table::get(match)`), never by the entry's `title`,
//! which may be the player's own (FixMatch `title`) or an m3u set's shortened one. An entry whose
//! system has no kept table, or whose match is no row of it, gets no art and no fetch. Nothing
//! else about the collection is sent: the request is `art <system> boxart <title>`, and the helper
//! puts the libretro system name and that title into the URL it asks raw.githubusercontent.com
//! for. With the console-wide `artwork` setting off nothing is fetched (no connection at all);
//! the art stored before is still served.
//!
//! **What comes back.** A WebP that passed the wire's `MAX_WEBP` and `webp_header_ok`
//! (`fetch::fetch_art`, the one check) is stored under a new token (`ruya_ids::art_token_from` of
//! fresh random bytes; the store refuses the current one) when the store's precondition holds
//! under the art writer's lock ([`Covers::store`]): the entry still exists, its system and match
//! are still the ones the fetch used, and artwork is still on. So a Delete, a FixMatch or artwork
//! turned off while a cover downloads leaves no file and no token. The room check comes first
//! (`art::room`: `art::ART_QUOTA` and `ruya_ids::ROM_RESERVE_BYTES`): refused and logged, nothing
//! evicted, and the run stops.
//!
//! **Locks** (the order is `collection.rs`'s, ADR-056): no lock is held across the helper
//! connection; the index is read under the collection's read lock before the fetch and again in
//! the store's precondition, which runs under the art writer's lock (art writer, then the
//! collection's lock: the order Delete and FixMatch keep, as they write the index before they take
//! the art writer). `Shared::job` is never taken here, so a Delete or a FixMatch during a download
//! answers at once instead of `busy`. The missed set's lock is a leaf.
//!
//! **Refusals** ([`Missed`]): `not-found` (the thumbnail does not exist) and `bad-image` (the
//! vetting refuses it, every time: an over-2048 px box art) are remembered by (system, match sha1)
//! in the state folder's `missed-art` and never asked again, after a restart too; never by entry id
//! or title, so a FixMatch to another row is asked by itself, a Delete needs no pruning and the
//! file names no game. DeleteArtwork clears it. `unreachable`, `timeout` and a connection that
//! fails stop the run until its next wake or start (one call, not one per cover, each of which
//! would wait out `fetch::WAIT`); they and a reply that broke the wire (a body that is no WebP
//! included) are not remembered.
//!
//! **The journal** names entry ids only, never a title.

use std::collections::BTreeSet;
use std::io;
use std::path::Path;
use std::sync::{Arc, Mutex};

use ruya_ids::ART_TOKEN_BYTES;
use ruya_jobs::table::{check_format, StateFile, StateRead, Unreadable};
use ruya_romfetch_wire::reply::Refusal;
use ruya_systems::System;

use crate::art::{ArtStore, StoreError};
use crate::collection::Shared;
use crate::fetch::{ArtSource, FetchError};
use crate::ident::Tables;
use crate::settings::SettingsStore;

/// The missed covers' file in the service's state folder.
pub const MISSED_FILE: &str = "missed-art";
/// Its format.
pub const MISSED_FORMAT: u64 = 1;
/// The most (system, match) rows it holds; a miss past it is not remembered (asked again at the
/// next start).
pub const MAX_MISSED: usize = 16_384;
/// Its largest file: the format line and `MAX_MISSED` lines of a system id (at most
/// `ruya_ids::MAX_SYSTEM_ID`), a space, a sha1 and a line feed.
const MAX_MISSED_BYTES: u64 =
    16 + MAX_MISSED as u64 * (ruya_ids::MAX_SYSTEM_ID + 2 + ruya_ids::SHA1_HEX) as u64;

/// One remembered miss: a system id and a match sha1.
type Row = (String, String);

/// The covers the helper refused for good (module docs), kept in a small state file of
/// rebuildable data (`ruya_jobs::table::StateFile`: a damaged file is moved to `.corrupt`).
/// Shared: the identification thread reads and adds, DeleteArtwork (the bus) clears. Its lock is
/// a leaf, held across its own small file's write only.
pub struct Missed {
    inner: Mutex<(StateFile, BTreeSet<Row>)>,
}

/// The file's text: `format 1`, then one `<system> <sha1>` line per row.
fn encode(rows: &BTreeSet<Row>) -> String {
    let mut text = format!("format {MISSED_FORMAT}\n");
    for (system, sha1) in rows {
        text.push_str(system);
        text.push(' ');
        text.push_str(sha1);
        text.push('\n');
    }
    text
}

/// The rows of the file's `bytes`: strictly its form (UTF-8, the format line, each line a valid
/// system id and sha1, every line ended, at most `MAX_MISSED` rows); anything else is damaged.
fn decode(bytes: &[u8]) -> Result<BTreeSet<Row>, Unreadable> {
    let corrupt = |why: &str| Unreadable::Corrupt(why.to_owned());
    let text = std::str::from_utf8(bytes).map_err(|_| corrupt("it is not UTF-8"))?;
    let body = text
        .strip_suffix('\n')
        .ok_or_else(|| corrupt("its last line is not ended"))?;
    let mut lines = body.split('\n');
    let format = lines
        .next()
        .and_then(|l| l.strip_prefix("format "))
        .and_then(|n| n.parse::<u64>().ok())
        .ok_or_else(|| corrupt("it has no format line"))?;
    check_format(format, MISSED_FORMAT)?;
    let mut rows = BTreeSet::new();
    for line in lines {
        let (system, sha1) = line
            .split_once(' ')
            .filter(|(s, h)| ruya_ids::valid_system_id(s) && ruya_ids::valid_sha1(h))
            .ok_or_else(|| corrupt("a line is not a system and a sha1"))?;
        rows.insert((system.to_owned(), sha1.to_owned()));
        if rows.len() > MAX_MISSED {
            return Err(corrupt("it holds more rows than its cap"));
        }
    }
    Ok(rows)
}

impl Missed {
    /// The missed covers of the state folder `state`, read once (none: no file, or a damaged one
    /// moved aside, logged by the policy).
    pub fn load(state: &Path) -> Missed {
        let mut file = StateFile::new(
            state.join(MISSED_FILE),
            MAX_MISSED_BYTES,
            "ruya-gamedata: missed covers",
        );
        let rows = match file.load(decode) {
            StateRead::Parsed(rows) => rows,
            StateRead::Absent | StateRead::Quarantined | StateRead::LeftAlone => BTreeSet::new(),
        };
        Missed {
            inner: Mutex::new((file, rows)),
        }
    }

    /// Whether the cover of `match_id` in `system` is a remembered miss.
    pub fn contains(&self, system: &str, match_id: &str) -> bool {
        self.inner
            .lock()
            .is_ok_and(|g| g.1.contains(&(system.to_owned(), match_id.to_owned())))
    }

    /// Remember the miss of `match_id` in `system` (written at once; a write that fails keeps it
    /// for this run, logged). Past `MAX_MISSED` rows it is not remembered.
    pub fn insert(&self, system: &str, match_id: &str) {
        if !ruya_ids::valid_system_id(system) || !ruya_ids::valid_sha1(match_id) {
            return;
        }
        let Ok(mut g) = self.inner.lock() else { return };
        let (file, rows) = &mut *g;
        if rows.len() >= MAX_MISSED {
            eprintln!(
                "ruya-gamedata: art: the missed covers are full ({MAX_MISSED}); not remembered"
            );
            return;
        }
        if rows.insert((system.to_owned(), match_id.to_owned())) {
            if let Err(e) = file.save(encode(rows).as_bytes()) {
                eprintln!("ruya-gamedata: art: the missed covers are not written ({e}); kept for this run");
            }
        }
    }

    /// Forget every miss (DeleteArtwork: the covers are asked again) and remove the file.
    pub fn clear(&self) {
        let Ok(mut g) = self.inner.lock() else { return };
        g.1.clear();
        if let Err(e) = g.0.remove() {
            eprintln!("ruya-gamedata: art: the missed covers' file is not removed: {e}");
        }
    }
}

/// What became of one cover ([`Covers::fetch`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Cover {
    /// Stored: its entry's record changed (`EntriesChanged` `changed`).
    Stored,
    /// Not wanted (no entry, unidentified, has art, a remembered miss, no table or row), or not
    /// stored this time (a broken reply, the precondition, a write that failed).
    Skipped,
    /// The helper refused it for good: remembered.
    Missed,
    /// Artwork is off, the helper is unreachable or timed out, or the folder has no room: the run
    /// stops until its next wake.
    Stop,
}

/// The random bytes of an art token (`mover::random_bytes`; a fake in tests).
pub type TokenBytes = Box<dyn FnMut() -> io::Result<[u8; ART_TOKEN_BYTES]> + Send>;
/// Where the journal lines go (`eprintln!`; captured in tests).
pub type Log = Box<dyn Fn(&str) + Send>;

/// What one cover is asked by, read before its fetch.
struct Want {
    system: System,
    match_id: String,
    title: String,
}

/// The cover fetch of the identification thread (module docs).
pub struct Covers {
    shared: Arc<Shared>,
    tables: Arc<Tables>,
    settings: Arc<SettingsStore>,
    art: Arc<ArtStore>,
    missed: Arc<Missed>,
    random: TokenBytes,
    log: Log,
}

impl Covers {
    pub fn new(
        shared: Arc<Shared>,
        tables: Arc<Tables>,
        settings: Arc<SettingsStore>,
        art: Arc<ArtStore>,
        missed: Arc<Missed>,
    ) -> Covers {
        Covers {
            shared,
            tables,
            settings,
            art,
            missed,
            random: Box::new(crate::mover::random_bytes::<ART_TOKEN_BYTES>),
            log: Box::new(|line| eprintln!("{line}")),
        }
    }

    /// These covers with another random source and journal (tests).
    pub fn with(mut self, random: TokenBytes, log: Log) -> Covers {
        self.random = random;
        self.log = log;
        self
    }

    fn artwork_on(settings: &SettingsStore) -> bool {
        // A settings store that cannot be read is off: nothing is fetched.
        settings.get().is_ok_and(|s| s.artwork)
    }

    /// Every entry whose cover is wanted now (`Work::ArtAll`): identified, filed under a system,
    /// without art, not a remembered miss. One read of the index; none with artwork off.
    pub fn wanted(&self) -> Vec<String> {
        if !Covers::artwork_on(&self.settings) {
            return Vec::new();
        }
        let Ok(c) = self.shared.read() else {
            return Vec::new();
        };
        let (Ok(index), Ok(tokens)) = (c.index(), self.art.tokens()) else {
            return Vec::new();
        };
        index
            .all()
            .iter()
            .filter(|e| e.identified() && !e.needs_system() && tokens.of(&e.id).is_empty())
            .filter(|e| !self.missed.contains(&e.system, e.match_id()))
            .map(|e| e.id.clone())
            .collect()
    }

    /// What the cover of `id` is asked by, when it is wanted (module docs); the collection's lock
    /// is held for the entry only, the table read after it.
    fn want(&self, id: &str) -> Option<Want> {
        let (system, match_id) = {
            let c = self.shared.read().ok()?;
            let e = c.index().ok()?.get(id)?;
            let has_art = !self.art.tokens().ok()?.of(id).is_empty();
            if !e.identified() || e.needs_system() || has_art {
                return None;
            }
            if self.missed.contains(&e.system, e.match_id()) {
                return None;
            }
            let system = c.systems_file().get(&e.system).cloned()?;
            (system, e.match_id().to_owned())
        };
        let table = self.tables.get(&system.id)?;
        let title = table.get(&match_id)?.title.clone();
        Some(Want {
            system,
            match_id,
            title,
        })
    }

    /// Fetch and store the cover of `id` through `source` (module docs): no lock is held while
    /// the source is asked.
    pub fn fetch(&mut self, id: &str, source: &impl ArtSource) -> Cover {
        if !Covers::artwork_on(&self.settings) {
            return Cover::Stop;
        }
        let Some(want) = self.want(id) else {
            return Cover::Skipped;
        };
        match source.boxart(&want.system, &want.title) {
            Ok(bytes) => self.store(id, &want, &bytes),
            Err(FetchError::Refused(r @ (Refusal::NotFound | Refusal::BadImage))) => {
                self.missed.insert(&want.system.id, &want.match_id);
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: the helper refused: {r}; not asked again"
                ));
                Cover::Missed
            }
            Err(
                e @ (FetchError::Refused(Refusal::Unreachable | Refusal::Timeout)
                | FetchError::Io(_)),
            ) => {
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: {e}; the art fetch stops until its next wake"
                ));
                Cover::Stop
            }
            Err(e) => {
                (self.log)(&format!("ruya-gamedata: art: {id}: {e}"));
                Cover::Skipped
            }
        }
    }

    /// Store `bytes` as `id`'s art under a new token. The precondition runs inside
    /// `ArtStore::store`, under the art writer's lock: artwork still on, then the entry read again
    /// under the collection's read lock (art writer -> collection, the service's lock order), its
    /// system and match still the fetch's. `Shared::job` is never taken.
    fn store(&mut self, id: &str, want: &Want, bytes: &[u8]) -> Cover {
        let token = match (self.random)() {
            Ok(b) => ruya_ids::art_token_from(b),
            Err(e) => {
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: no random bytes for a token: {e}"
                ));
                return Cover::Skipped;
            }
        };
        let (shared, settings) = (&self.shared, &self.settings);
        let may = || {
            if !Covers::artwork_on(settings) {
                return Err("artwork was turned off".to_owned());
            }
            let c = shared.read().map_err(|s| s.as_str().to_owned())?;
            let index = c.index().map_err(|s| s.as_str().to_owned())?;
            match index.get(id) {
                None => Err("the entry was deleted".to_owned()),
                Some(e) if e.system != want.system.id || e.match_id() != want.match_id => {
                    Err("its match changed".to_owned())
                }
                Some(_) => Ok(()),
            }
        };
        match self.art.store(id, &token, bytes, may) {
            Ok(()) => {
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: stored, {} bytes",
                    bytes.len()
                ));
                Cover::Stored
            }
            Err(StoreError::Full(why)) => {
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: refused, no room ({why}); the art fetch stops until its next wake"
                ));
                Cover::Stop
            }
            Err(e) => {
                (self.log)(&format!("ruya-gamedata: art: {id}: {e}"));
                Cover::Skipped
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::art::ART_QUOTA;
    use crate::collection::Work;
    use crate::fetch::tests::webp;
    use crate::ident::tests::{encode, row, FakeSource, Gate, Ident};
    use crate::ident::Identifier;
    use crate::manage::{self, Fix};
    use crate::settings::Setting;
    use std::collections::HashMap;
    use std::sync::mpsc;

    /// `n` NES entries imported and identified (rows "Game <i> (USA)"), and a helper that has a
    /// cover for each of them; their ids in the order imported.
    fn identified(t: &mut Ident, n: usize) -> (Vec<String>, FakeSource) {
        let names: Vec<(String, Vec<u8>)> = (0..n)
            .map(|i| (format!("g{i}.nes"), format!("nes {i}").into_bytes()))
            .collect();
        let staged: Vec<_> = names
            .iter()
            .map(|(name, bytes)| t.w.stage.entry(0, &[(name.as_str(), bytes.as_slice())]))
            .collect();
        let ids = t.import(&staged);
        let rows: Vec<_> = names
            .iter()
            .enumerate()
            .map(|(i, (_, bytes))| row(bytes, &format!("Game {i} (USA)"), "USA"))
            .collect();
        let source = FakeSource {
            dats: HashMap::from([("nes".into(), encode(&rows))]),
            covers: (0..n)
                .map(|i| (format!("Game {i} (USA)"), webp(100 + i)))
                .collect(),
            ..FakeSource::default()
        };
        let mut matched = t.identifier(&source).pass("nes", &mut t.w.store);
        matched.sort();
        let mut want = ids.clone();
        want.sort();
        assert_eq!(matched, want, "all identified");
        source.calls.lock().unwrap().clear();
        t.take_work();
        (ids, source)
    }

    fn token(t: &Ident, id: &str) -> String {
        t.w.art.tokens().unwrap().of(id).to_owned()
    }

    fn art_files(t: &Ident) -> Vec<String> {
        let mut n: Vec<String> = std::fs::read_dir(t.w.art_dir.path())
            .unwrap()
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            .collect();
        n.sort();
        n
    }

    /// Run the identification thread over `work` (the senders dropped first) and return what it
    /// announced.
    fn run(t: &Ident, source: &FakeSource, work: Vec<Work>) -> Vec<Vec<String>> {
        let (tx, rx) = mpsc::channel();
        for w in work {
            tx.send(w).unwrap();
        }
        drop(tx);
        let announced = std::sync::Mutex::new(Vec::new());
        t.identifier(source).run(rx, t.w.state.path(), |c| {
            announced.lock().unwrap().push(c.to_vec())
        });
        announced.into_inner().unwrap()
    }

    /// Criterion: only identified entries are fetched, box art only, by the matched row's raw dat
    /// title: a FixMatch title is never sent; an unidentified entry and an entry whose system has
    /// no kept table are never asked. The stored WebP is the entry's art.
    #[test]
    fn only_identified_entries_are_fetched_by_the_rows_raw_title() {
        let mut t = Ident::new();
        let (ids, source) = identified(&mut t, 1);
        let unknown = t.w.stage.entry(0, &[("u.nes", b"no row")]);
        let unknown = t.import(&[unknown]);
        let fixed = manage::fix_match(
            &t.shared,
            &t.tables,
            &t.w.art,
            &mut t.w.fs,
            &mut t.w.store,
            &ids[0],
            &Fix::Title("My Own Name".into()),
        );
        assert_eq!(fixed, Ok(true));
        assert_eq!(t.entry(&ids[0]).title, "My Own Name");
        let mut covers = t.covers();
        assert_eq!(covers.fetch(&unknown[0], &&source), Cover::Skipped);
        assert!(
            source.art_calls().is_empty(),
            "an unidentified entry is never asked"
        );
        assert_eq!(covers.fetch(&ids[0], &&source), Cover::Stored);
        assert_eq!(
            source.art_calls(),
            ["art nes Game 0 (USA)"],
            "the row's title, boxart"
        );
        let file = ruya_ids::art_file_name(&ids[0], &token(&t, &ids[0])).unwrap();
        assert_eq!(
            std::fs::read(t.w.art_dir.path().join(file)).unwrap(),
            webp(100)
        );
        // Has art now: not asked again.
        assert_eq!(covers.fetch(&ids[0], &&source), Cover::Skipped);
        assert_eq!(source.art_calls().len(), 1);
        // No kept table for the system: no art and no fetch.
        t.w.art.remove(&ids).unwrap();
        let empty = tempfile::tempdir().unwrap();
        let mut no_table = Covers::new(
            Arc::clone(&t.shared),
            Arc::new(Tables::in_state(empty.path())),
            Arc::clone(&t.settings),
            Arc::clone(&t.w.art),
            Arc::clone(&t.missed),
        );
        assert_eq!(no_table.fetch(&ids[0], &&source), Cover::Skipped);
        assert_eq!(source.art_calls().len(), 1, "no table, no fetch");
    }

    /// Criterion: artwork off means no fetch at all (0 calls, nothing listed as wanted), and the
    /// art stored before is still served.
    #[test]
    fn artwork_off_fetches_no_cover_and_keeps_serving_the_stored_one() {
        let mut t = Ident::new();
        let (ids, source) = identified(&mut t, 2);
        assert_eq!(t.covers().fetch(&ids[0], &&source), Cover::Stored);
        let served = token(&t, &ids[0]);
        t.settings.set(Setting::Artwork(false)).unwrap();
        assert!(t.covers().wanted().is_empty());
        let announced = run(&t, &source, vec![Work::ArtAll, Work::Art(ids.clone())]);
        assert!(announced.is_empty());
        assert_eq!(source.art_calls().len(), 1, "off: not one more call");
        assert_eq!(token(&t, &ids[0]), served, "stored art is still served");
        assert_eq!(token(&t, &ids[1]), "");
    }

    /// Criterion: `not-found` and `bad-image` are remembered by (system, match) and survive a
    /// restart (not asked again); `unreachable` and a reply that is not a WebP are not remembered.
    #[test]
    fn a_not_found_survives_a_restart_and_unreachable_is_not_remembered() {
        let mut t = Ident::new();
        let (ids, mut source) = identified(&mut t, 2);
        source.covers.clear();
        assert_eq!(t.covers().fetch(&ids[0], &&source), Cover::Missed);
        let sha = t.entry(&ids[0]).match_id().to_owned();
        assert!(t.missed.contains("nes", &sha));
        // A restart: the file is read again, the cover is not asked.
        let again = Missed::load(t.w.state.path());
        assert!(again.contains("nes", &sha));
        let mut covers = Covers::new(
            Arc::clone(&t.shared),
            Arc::clone(&t.tables),
            Arc::clone(&t.settings),
            Arc::clone(&t.w.art),
            Arc::new(again),
        );
        assert_eq!(covers.fetch(&ids[0], &&source), Cover::Skipped);
        assert_eq!(source.art_calls().len(), 1, "not asked again");
        assert!(!t.covers().wanted().contains(&ids[0]));
        let text = std::fs::read_to_string(t.w.state.path().join(MISSED_FILE)).unwrap();
        assert_eq!(
            text,
            format!("format 1\nnes {sha}\n"),
            "no title, no entry id"
        );
        // bad-image: remembered; unreachable and timeout: not.
        let sha1 = t.entry(&ids[1]).match_id().to_owned();
        for (refusal, kept) in [
            (Refusal::Unreachable, false),
            (Refusal::Timeout, false),
            (Refusal::BadImage, true),
        ] {
            source.art_error = Some(refusal);
            t.covers().fetch(&ids[1], &&source);
            assert_eq!(
                Missed::load(t.w.state.path()).contains("nes", &sha1),
                kept,
                "{refusal}"
            );
        }
        // DeleteArtwork's clear: asked again.
        t.missed.clear();
        assert!(!Missed::load(t.w.state.path()).contains("nes", &sha));
        assert!(!t.w.state.path().join(MISSED_FILE).exists());
    }

    /// A body that broke the wire (fetch.rs refuses a non-WebP that way) stores nothing and is not
    /// remembered: the run goes on to the next cover.
    #[test]
    fn a_broken_reply_stores_nothing_and_is_not_remembered() {
        struct Broken;
        impl ArtSource for Broken {
            fn boxart(&self, _: &System, _: &str) -> Result<Vec<u8>, FetchError> {
                Err(FetchError::Wire(ruya_seqpacket::WireError(
                    "the body is not a WebP",
                )))
            }
        }
        let mut t = Ident::new();
        let (ids, _) = identified(&mut t, 1);
        assert_eq!(t.covers().fetch(&ids[0], &Broken), Cover::Skipped);
        assert!(art_files(&t).is_empty());
        assert!(!t.missed.contains("nes", t.entry(&ids[0]).match_id()));
    }

    /// Criterion and trigger 1: the thread fetches the covers of the entries a pass just matched,
    /// one at a time, and announces each arriving cover as `changed`; every stored cover has a new
    /// token (the draws 1, 2, 3).
    #[test]
    fn a_pass_s_matches_get_their_covers_and_each_arrival_is_announced() {
        let mut t = Ident::new();
        let names = [("a.nes", b"nes a"), ("b.nes", b"nes b")];
        let staged: Vec<_> = names
            .iter()
            .map(|(n, b)| t.w.stage.entry(0, &[(*n, b.as_slice())]))
            .collect();
        let ids = t.import(&staged);
        let source = FakeSource {
            dats: HashMap::from([(
                "nes".into(),
                encode(&[
                    row(b"nes a", "A (USA)", "USA"),
                    row(b"nes b", "B (USA)", "USA"),
                ]),
            )]),
            covers: HashMap::from([("A (USA)".into(), webp(20)), ("B (USA)".into(), webp(30))]),
            ..FakeSource::default()
        };
        let announced = run(&t, &source, vec![Work::Systems(vec!["nes".into()])]);
        let mut sorted = ids.clone();
        sorted.sort();
        assert_eq!(announced[0].len(), 2, "the matches");
        assert_eq!(
            &announced[1..],
            [vec![sorted[0].clone()], vec![sorted[1].clone()]]
        );
        assert_eq!(source.art_calls().len(), 2);
        let tokens: Vec<String> = sorted.iter().map(|id| token(&t, id)).collect();
        assert_eq!(
            tokens,
            [
                ruya_ids::art_token_from([1; ruya_ids::ART_TOKEN_BYTES]),
                ruya_ids::art_token_from([2; ruya_ids::ART_TOKEN_BYTES])
            ]
        );
        // DeleteArtwork, then ArtAll: each downloads again under a token never used before.
        assert_eq!(t.w.art.delete_all().1, Ok(()));
        run(&t, &source, vec![Work::ArtAll]);
        assert_eq!(source.art_calls().len(), 4);
        assert_eq!(
            token(&t, &sorted[0]),
            ruya_ids::art_token_from([3; ruya_ids::ART_TOKEN_BYTES])
        );
    }

    /// Trigger 2 (the start's ArtAll): every identified entry without art and without a remembered
    /// miss is wanted, nothing else.
    #[test]
    fn every_identified_entry_without_art_or_a_miss_is_wanted() {
        let mut t = Ident::new();
        let (ids, source) = identified(&mut t, 3);
        let unknown = t.w.stage.entry(0, &[("u.nes", b"no row")]);
        t.import(&[unknown]);
        assert_eq!(t.covers().fetch(&ids[0], &&source), Cover::Stored);
        t.missed.insert("nes", t.entry(&ids[1]).match_id());
        assert_eq!(t.covers().wanted(), [ids[2].clone()]);
    }

    /// No starvation: a dat pass woken during a run of covers is passed after the cover being
    /// fetched, before the next one.
    #[test]
    fn a_dat_pass_comes_between_two_covers() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 3);
        let psx = t.w.stage.entry(0, &[("p.bin", b"psx a")]);
        t.import(&[psx]);
        t.take_work();
        source
            .dats
            .insert("psx".into(), encode(&[row(b"psx a", "P (USA)", "USA")]));
        let (tx, rx) = mpsc::channel();
        let wake = std::sync::Mutex::new(Some(tx.clone()));
        source.during_art = Some(Box::new(move |n| {
            if n == 1 {
                if let Some(tx) = wake.lock().unwrap().take() {
                    tx.send(Work::Systems(vec!["psx".into()])).unwrap();
                }
            }
        }));
        tx.send(Work::ArtAll).unwrap();
        drop(tx);
        t.identifier(&source).run(rx, t.w.state.path(), |_| {});
        let calls = source.calls();
        assert!(calls[0].starts_with("art nes Game "), "{calls:?}");
        assert_eq!(
            calls[1], "dat psx",
            "the pass before the next cover: {calls:?}"
        );
        assert_eq!(
            source.art_calls().len(),
            4,
            "3 nes covers and the new psx match's"
        );
    }

    /// `unreachable` (and a timeout, a socket that fails) stops the run: N covers are one call.
    #[test]
    fn unreachable_stops_the_run_after_one_call() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 4);
        source.art_error = Some(Refusal::Unreachable);
        run(&t, &source, vec![Work::ArtAll]);
        assert_eq!(source.art_calls().len(), 1);
        // The next wake runs again.
        run(&t, &source, vec![Work::ArtAll]);
        assert_eq!(source.art_calls().len(), 2);
    }

    /// Criterion: below the reserve (or over the quota) the cover is refused and logged, nothing
    /// else is removed, and the run stops.
    #[test]
    fn no_room_refuses_logs_and_stops_the_run() {
        let mut t = Ident::new();
        let (ids, source) = identified(&mut t, 3);
        assert_eq!(t.covers().fetch(&ids[0], &&source), Cover::Stored);
        let kept = art_files(&t);
        let full = Arc::new(crate::art::ArtStore::with_room(
            t.w.art_dir.path(),
            t.w.art_dir.path(),
            ART_QUOTA,
            Box::new(|| Ok(ruya_ids::ROM_RESERVE_BYTES)),
        ));
        full.load();
        let (log, lines) = (Arc::clone(&t.log), Arc::clone(&t.log));
        let covers = Covers::new(
            Arc::clone(&t.shared),
            Arc::clone(&t.tables),
            Arc::clone(&t.settings),
            full,
            Arc::clone(&t.missed),
        )
        .with(
            Box::new(|| Ok([9; ruya_ids::ART_TOKEN_BYTES])),
            Box::new(move |l| log.lock().unwrap().push(l.to_owned())),
        );
        let (tx, rx) = mpsc::channel();
        tx.send(Work::ArtAll).unwrap();
        drop(tx);
        Identifier::new(
            Arc::clone(&t.shared),
            Arc::clone(&t.tables),
            Arc::clone(&t.settings),
            &source,
            covers,
        )
        .run(rx, t.w.state.path(), |_| {});
        assert_eq!(
            source.art_calls().len(),
            2,
            "one stored before, then one refused"
        );
        assert_eq!(art_files(&t), kept, "nothing written, nothing removed");
        assert!(lines
            .lock()
            .unwrap()
            .iter()
            .any(|l| l.contains("refused, no room")));
    }

    /// Trigger 4: a FixMatch to another row removes the old cover and fetches exactly one new one,
    /// by the new row's title.
    #[test]
    fn a_fix_match_fetches_exactly_one_cover_of_the_new_row() {
        let mut t = Ident::new();
        let (ids, source) = identified(&mut t, 2);
        assert_eq!(t.covers().fetch(&ids[0], &&source), Cover::Stored);
        let other = t.entry(&ids[1]).match_id().to_owned();
        let fixed = manage::fix_match(
            &t.shared,
            &t.tables,
            &t.w.art,
            &mut t.w.fs,
            &mut t.w.store,
            &ids[0],
            &Fix::Match(other),
        );
        assert_eq!(fixed, Ok(true));
        assert_eq!(token(&t, &ids[0]), "", "the old cover went");
        let work = t.take_work();
        assert_eq!(work, [Work::Art(vec![ids[0].clone()])]);
        let announced = run(&t, &source, work);
        assert_eq!(announced, [vec![ids[0].clone()]]);
        assert_eq!(
            source.art_calls(),
            ["art nes Game 0 (USA)", "art nes Game 1 (USA)"],
            "exactly one new fetch, the new row's title"
        );
    }

    /// No title reaches the journal: the lines of a stored cover, a miss, an unreachable helper
    /// and no room name entry ids only.
    #[test]
    fn the_journal_names_no_title() {
        let mut t = Ident::new();
        let (ids, mut source) = identified(&mut t, 3);
        t.covers().fetch(&ids[0], &&source);
        source.covers.clear();
        t.covers().fetch(&ids[1], &&source);
        source.art_error = Some(Refusal::Unreachable);
        t.covers().fetch(&ids[2], &&source);
        let lines = t.log.lock().unwrap().clone();
        assert_eq!(lines.len(), 3, "{lines:?}");
        for (line, id) in lines.iter().zip(&ids) {
            assert!(line.contains(id.as_str()), "{line}");
            assert!(!line.contains("Game") && !line.contains("USA"), "{line}");
        }
    }

    /// A fetch blocked mid-download while `race` runs on this thread; what it returns.
    fn racing(t: &mut Ident, race: impl FnOnce(&mut Ident, &str)) -> (Cover, String) {
        let (ids, mut source) = identified(t, 1);
        let (started_tx, started) = mpsc::channel();
        let (go, go_rx) = mpsc::channel();
        source.gate = Some(Gate {
            started: std::sync::Mutex::new(started_tx),
            go: std::sync::Mutex::new(go_rx),
        });
        let covers = t.covers();
        let id = ids[0].clone();
        let done = std::thread::scope(|s| {
            let fetch = s.spawn(|| {
                let mut covers = covers;
                covers.fetch(&id, &&source)
            });
            started.recv().unwrap();
            race(t, &id);
            go.send(()).unwrap();
            fetch.join().unwrap()
        });
        (done, id)
    }

    /// Race: a Delete during a cover's download answers at once (the fetch holds no change lock)
    /// and the cover is not stored: no file, no token.
    #[test]
    fn a_delete_during_a_fetch_leaves_no_file() {
        let mut t = Ident::new();
        let (done, id) = racing(&mut t, |t, id| {
            let deleted = manage::delete(
                &t.shared,
                &mut t.w.fs,
                &mut t.w.store,
                &t.w.art,
                &[id.to_owned()],
            );
            assert_eq!(deleted, Ok(vec![id.to_owned()]), "not busy");
        });
        assert_eq!(done, Cover::Skipped);
        assert!(art_files(&t).is_empty());
        assert_eq!(token(&t, &id), "");
    }

    /// Race: a FixMatch to another row during the old row's download stores nothing (the old
    /// game's cover never lands on the new match).
    #[test]
    fn a_fix_match_during_a_fetch_leaves_no_file() {
        let mut t = Ident::new();
        let other = row(b"another", "Other (USA)", "USA");
        let (done, id) = racing(&mut t, |t, id| {
            let mut rows: Vec<_> = t.tables.get("nes").unwrap().rows().to_vec();
            rows.push(other.clone());
            t.tables.store("nes", &encode(&rows)).unwrap();
            let fixed = manage::fix_match(
                &t.shared,
                &t.tables,
                &t.w.art,
                &mut t.w.fs,
                &mut t.w.store,
                id,
                &Fix::Match(other.sha1.clone()),
            );
            assert_eq!(fixed, Ok(true), "not busy");
        });
        assert_eq!(done, Cover::Skipped);
        assert!(art_files(&t).is_empty());
        assert_eq!(token(&t, &id), "");
    }

    /// Race: artwork turned off during a download stores nothing.
    #[test]
    fn artwork_off_during_a_fetch_leaves_no_file() {
        let mut t = Ident::new();
        let (done, id) = racing(&mut t, |t, _| {
            t.settings.set(Setting::Artwork(false)).unwrap();
        });
        assert_eq!(done, Cover::Skipped);
        assert!(art_files(&t).is_empty());
        assert_eq!(token(&t, &id), "");
    }

    /// The missed file: strictly its form (a damaged one moved to `.corrupt`, starting empty), at
    /// most MAX_MISSED rows; a newer format is left alone.
    #[test]
    fn a_damaged_missed_file_is_moved_aside() {
        let sha = "a".repeat(40);
        assert_eq!(
            decode(format!("format 1\nnes {sha}\n").as_bytes())
                .unwrap()
                .len(),
            1
        );
        assert_eq!(decode(b"format 1\n").unwrap().len(), 0);
        for bad in [
            format!("format 1\nnes {sha}"),
            format!("format 1\nNES {sha}\n"),
            format!("format 1\nnes {}\n", "A".repeat(40)),
            format!("format 1\nnes  {sha}\n"),
            "format 1\n\n".to_owned(),
            format!("nes {sha}\n"),
            format!("format 0\nnes {sha}\n"),
        ] {
            assert!(
                matches!(decode(bad.as_bytes()), Err(Unreadable::Corrupt(_))),
                "{bad:?}"
            );
        }
        assert!(matches!(decode(b"format 2\n"), Err(Unreadable::Newer(2))));
        let mut many = String::from("format 1\n");
        for n in 0..=MAX_MISSED {
            many.push_str(&format!("nes {n:040x}\n"));
        }
        assert!(many.len() as u64 <= MAX_MISSED_BYTES);
        assert!(matches!(
            decode(many.as_bytes()),
            Err(Unreadable::Corrupt(_))
        ));
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join(MISSED_FILE), b"garbage").unwrap();
        let m = Missed::load(dir.path());
        assert!(!m.contains("nes", &sha));
        assert!(dir.path().join(format!("{MISSED_FILE}.corrupt")).exists());
        m.insert("nes", &sha);
        assert!(Missed::load(dir.path()).contains("nes", &sha));
    }
}
