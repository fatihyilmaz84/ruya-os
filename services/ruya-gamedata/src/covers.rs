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
//! are still the ones the fetch used, and artwork is still on. So a Delete, a FixMatch, a SetSystem or artwork
//! turned off while a cover downloads leaves no file and no token. The room check comes first
//! (`art::room`: `art::ART_QUOTA` and `ruya_ids::ROM_RESERVE_BYTES`): refused and logged, nothing
//! evicted, and the run stops.
//!
//! **Locks** (the order is `collection.rs`'s, ADR-056): no lock is held across the helper
//! connection; the index is read under the collection's read lock before the fetch and again in
//! the store's precondition, which runs under the art writer's lock (art writer, then the
//! collection's lock: the order FixMatch and SetSystem keep, as they write the index while they hold
//! the art writer; Delete takes the two in turn). `Shared::job` is never taken here, so a Delete or a FixMatch during a download
//! answers at once instead of `busy`. The missed set's lock is a leaf.
//!
//! **Refusals** ([`Missed`], `missed.rs`): `not-found` (the thumbnail does not exist) and `bad-image`
//! (the vetting refuses it, every time: an over-2048 px box art) are remembered and never asked
//! again until DeleteArtwork forgets them. After `unreachable`, `timeout`, `try-later` (HTTP 403, 429,
//! 5xx) the picture is set aside until the next try, and one more request tells whether the run goes
//! on (`schedule.rs`); a connection that cannot be made or times out stops the run at once (another
//! call would wait out `fetch::WAIT` too). Neither is written to disk. A reply that is of no use (it
//! broke the wire, a body that is no WebP included, or a new connection ended without one) skips
//! that cover until the service's next start, and the run goes on.
//!
//! **The journal** names entry ids only, never a title.

use std::collections::HashSet;
use std::io;
use std::sync::Arc;

use ruya_ids::ART_TOKEN_BYTES;
use ruya_romfetch_wire::reply::Refusal;
use ruya_romfetch_wire::request::ArtKind;
use ruya_systems::System;

use crate::art::{ArtStore, StoreError};
use crate::collection::Shared;
use crate::fetch::{ArtSource, FetchError, Later};
use crate::ident::Tables;
use crate::index::Entry;
use crate::missed::Missed;
use crate::schedule::Wanted;
use crate::settings::SettingsStore;

/// What became of one cover ([`Covers::fetch`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Cover {
    /// Stored: its entry's record changed (`EntriesChanged` `changed`).
    Stored,
    /// Not asked: no entry, unidentified, has art, a remembered miss, skipped before, no table or
    /// row.
    NotWanted,
    /// Asked and not stored: no usable answer (skipped until the service's next start), the
    /// precondition, a write that failed.
    Skipped,
    /// The helper refused it for good: remembered.
    Missed,
    /// The server or the helper cannot answer it now: it is set aside until the next try.
    Later(Later),
    /// Not asked, artwork is off: the run stops until its next wake.
    Off,
    /// The folder has no room: the run stops until its next wake.
    Full,
}

/// The random bytes of an art token (`fsio::random_bytes`; a fake in tests).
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
    /// The (system, match) pairs asked in this run of the service without a usable answer: a broken
    /// reply, a connection that ended without one. Not asked again until its next start.
    skipped: HashSet<(String, String)>,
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
            skipped: HashSet::new(),
            random: Box::new(crate::fsio::random_bytes::<ART_TOKEN_BYTES>),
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
    pub fn wanted(&self) -> Vec<Wanted> {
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
            .filter(|e| !self.answered(e))
            .map(Wanted::from)
            .collect()
    }

    /// Those of the entries `ids` that the index has, with their place in the queue.
    pub fn listed(&self, ids: &[String]) -> Vec<Wanted> {
        let Ok(c) = self.shared.read() else {
            return Vec::new();
        };
        let Ok(index) = c.index() else {
            return Vec::new();
        };
        let entries = ids.iter().filter_map(|id| index.get(id));
        entries.map(Wanted::from).collect()
    }

    /// Whether the cover of `e`'s match was asked before and is not to be asked again.
    fn answered(&self, e: &Entry) -> bool {
        self.missed
            .contains(&e.system, e.match_id(), ArtKind::Boxart)
            || self
                .skipped
                .contains(&(e.system.clone(), e.match_id().to_owned()))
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
            if self.answered(e) {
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
    pub fn fetch(&mut self, id: &str, source: &mut impl ArtSource) -> Cover {
        if !Covers::artwork_on(&self.settings) {
            return Cover::Off;
        }
        let Some(want) = self.want(id) else {
            return Cover::NotWanted;
        };
        match source.boxart(&want.system, &want.title) {
            Ok(bytes) => self.store(id, &want, &bytes),
            Err(FetchError::Refused(r @ (Refusal::NotFound | Refusal::BadImage))) => {
                self.missed
                    .insert(&want.system.id, &want.match_id, ArtKind::Boxart);
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: the helper refused: {r}; not asked again"
                ));
                Cover::Missed
            }
            Err(e) => {
                if let Some(later) = e.later() {
                    (self.log)(&format!("ruya-gamedata: art: {id}: {e}; asked again later"));
                    return Cover::Later(later);
                }
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: {e}; skipped until the next start"
                ));
                self.skipped.insert((want.system.id, want.match_id));
                Cover::Skipped
            }
        }
    }

    /// The run ended or stopped: what it learned is on disk.
    pub fn end_run(&self) {
        self.missed.flush();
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
                Cover::Full
            }
            Err(e) => {
                (self.log)(&format!("ruya-gamedata: art: {id}: {e}"));
                Cover::Skipped
            }
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::art::ART_QUOTA;
    use crate::collection::Work;
    use crate::fetch::tests::webp;
    use crate::ident::tests::{encode, row, FakeSource, Gate, Ident};
    use crate::manage::{self, Fix};
    use crate::missed::MISSED_FILE;
    use crate::settings::Setting;
    use std::collections::HashMap;
    use std::sync::mpsc;

    /// `n` NES entries imported and identified (rows "Game <i> (USA)"), and a helper that has a
    /// cover for each of them; their ids in the order imported.
    pub(crate) fn identified(t: &mut Ident, n: usize) -> (Vec<String>, FakeSource) {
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
            &mut t.w.store,
            &ids[0],
            &Fix::Title("My Own Name".into()),
        );
        assert_eq!(fixed, Ok(true));
        assert_eq!(t.entry(&ids[0]).title, "My Own Name");
        let mut covers = t.covers();
        assert_eq!(covers.fetch(&unknown[0], &mut &source), Cover::NotWanted);
        assert!(
            source.art_calls().is_empty(),
            "an unidentified entry is never asked"
        );
        assert_eq!(covers.fetch(&ids[0], &mut &source), Cover::Stored);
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
        assert_eq!(covers.fetch(&ids[0], &mut &source), Cover::NotWanted);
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
        assert_eq!(no_table.fetch(&ids[0], &mut &source), Cover::NotWanted);
        assert_eq!(source.art_calls().len(), 1, "no table, no fetch");
    }

    /// Criterion: artwork off means no fetch at all (0 calls, nothing listed as wanted), and the
    /// art stored before is still served.
    #[test]
    fn artwork_off_fetches_no_cover_and_keeps_serving_the_stored_one() {
        let mut t = Ident::new();
        let (ids, source) = identified(&mut t, 2);
        assert_eq!(t.covers().fetch(&ids[0], &mut &source), Cover::Stored);
        let served = token(&t, &ids[0]);
        t.settings.set(Setting::Artwork(false)).unwrap();
        assert!(t.covers().wanted().is_empty());
        let announced = t.run(&source, vec![Work::ArtAll, Work::Art(ids.clone())]);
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
        assert_eq!(t.covers().fetch(&ids[0], &mut &source), Cover::Missed);
        let sha = t.entry(&ids[0]).match_id().to_owned();
        assert!(t.missed.contains("nes", &sha, ArtKind::Boxart));
        t.covers().end_run();
        // A restart: the file is read again, the cover is not asked.
        let again = Missed::load(t.w.state.path());
        assert!(again.contains("nes", &sha, ArtKind::Boxart));
        let mut covers = Covers::new(
            Arc::clone(&t.shared),
            Arc::clone(&t.tables),
            Arc::clone(&t.settings),
            Arc::clone(&t.w.art),
            Arc::new(again),
        );
        assert_eq!(covers.fetch(&ids[0], &mut &source), Cover::NotWanted);
        assert_eq!(source.art_calls().len(), 1, "not asked again");
        assert!(t.covers().wanted().iter().all(|w| w.id != ids[0]));
        let text = std::fs::read_to_string(t.w.state.path().join(MISSED_FILE)).unwrap();
        assert_eq!(
            text,
            format!("format 2\nnes {sha} boxart\n"),
            "no title, no entry id"
        );
        // bad-image: remembered; unreachable and timeout: not.
        let sha1 = t.entry(&ids[1]).match_id().to_owned();
        for (refusal, kept) in [
            (Refusal::Unreachable, false),
            (Refusal::Timeout, false),
            (Refusal::TryLater, false),
            (Refusal::BadImage, true),
        ] {
            source.art_error = Some(refusal);
            t.covers().fetch(&ids[1], &mut &source);
            t.covers().end_run();
            assert_eq!(
                Missed::load(t.w.state.path()).contains("nes", &sha1, ArtKind::Boxart),
                kept,
                "{refusal}"
            );
        }
        // DeleteArtwork's clear: asked again.
        t.missed.clear();
        assert!(!Missed::load(t.w.state.path()).contains("nes", &sha, ArtKind::Boxart));
        assert!(!t.w.state.path().join(MISSED_FILE).exists());
    }

    /// A body that broke the wire (fetch.rs refuses a non-WebP that way) stores nothing and is not
    /// remembered: the run goes on to the next cover.
    #[test]
    fn a_broken_reply_stores_nothing_and_is_not_remembered() {
        struct Broken;
        impl ArtSource for Broken {
            fn boxart(&mut self, _: &System, _: &str) -> Result<Vec<u8>, FetchError> {
                Err(FetchError::Wire(ruya_seqpacket::WireError(
                    "the body is not a WebP",
                )))
            }
            fn close(&mut self) {}
        }
        let mut t = Ident::new();
        let (ids, _) = identified(&mut t, 1);
        assert_eq!(t.covers().fetch(&ids[0], &mut Broken), Cover::Skipped);
        assert!(art_files(&t).is_empty());
        assert!(!t
            .missed
            .contains("nes", t.entry(&ids[0]).match_id(), ArtKind::Boxart));
    }

    /// Criterion and trigger 1: the thread fetches the covers of the entries a pass just matched,
    /// one at a time, and announces each arriving cover as `changed`; every stored cover has a new
    /// token (the draws 1, 2, 3).
    #[test]
    fn a_pass_s_matches_get_their_covers_and_the_arrivals_are_announced() {
        let mut t = Ident::new();
        let names = [("a.nes", b"nes a"), ("b.nes", b"nes b")];
        let staged: Vec<_> = names
            .iter()
            .map(|(n, b)| t.w.stage.entry(0, &[(*n, b.as_slice())]))
            .collect();
        let mut ids = t.import(&staged);
        // By title, whatever its case.
        ids.reverse();
        let source = FakeSource {
            dats: HashMap::from([(
                "nes".into(),
                encode(&[
                    row(b"nes a", "Beta (USA)", "USA"),
                    row(b"nes b", "alpha (USA)", "USA"),
                ]),
            )]),
            covers: HashMap::from([
                ("Beta (USA)".into(), webp(20)),
                ("alpha (USA)".into(), webp(30)),
            ]),
            ..FakeSource::default()
        };
        let announced = t.run(&source, vec![Work::Systems(vec!["nes".into()])]);
        assert_eq!(announced[0].len(), 2, "the matches");
        assert_eq!(announced[1], ids, "one group, by title");
        assert_eq!(announced.len(), 2);
        assert_eq!(source.art_calls().len(), 2);
        let tokens: Vec<String> = ids.iter().map(|id| token(&t, id)).collect();
        assert_eq!(
            tokens,
            [
                ruya_ids::art_token_from([1; ruya_ids::ART_TOKEN_BYTES]),
                ruya_ids::art_token_from([2; ruya_ids::ART_TOKEN_BYTES])
            ]
        );
        // DeleteArtwork, then ArtAll: each downloads again under a token never used before.
        assert_eq!(t.w.art.delete_all().1, Ok(()));
        t.run(&source, vec![Work::ArtAll]);
        assert_eq!(source.art_calls().len(), 4);
        assert_eq!(
            token(&t, &ids[0]),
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
        assert_eq!(t.covers().fetch(&ids[0], &mut &source), Cover::Stored);
        t.missed
            .insert("nes", t.entry(&ids[1]).match_id(), ArtKind::Boxart);
        let wanted = t.covers().wanted();
        assert_eq!(wanted, t.covers().listed(&ids[2..3]));
    }

    /// No starvation: a dat pass woken during a run of covers is passed after the cover being
    /// fetched, before the next one.
    #[test]
    fn a_dat_pass_comes_between_two_covers() {
        let mut t = Ident::new();
        let (ids, mut source) = identified(&mut t, 3);
        let psx = t.w.stage.entry(0, &[("p.bin", b"psx a")]);
        t.import(&[psx]);
        t.take_work();
        source
            .dats
            .insert("psx".into(), encode(&[row(b"psx a", "P (USA)", "USA")]));
        let time = t.time.clone();
        source.during = Some(Box::new(move |n| {
            if n == 1 {
                time.send(Work::Systems(vec!["psx".into()]));
            }
        }));
        t.run(&source, vec![Work::Art(ids)]);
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

    /// `unreachable` (and a timeout) stops the run with the second call, however many covers wait.
    #[test]
    fn unreachable_stops_the_run_after_two_calls() {
        let mut t = Ident::new();
        let (_, mut source) = identified(&mut t, 4);
        source.art_error = Some(Refusal::Unreachable);
        t.run(&source, vec![Work::ArtAll]);
        assert_eq!(source.art_calls().len(), 2);
        // The next wake runs again.
        t.run(&source, vec![Work::ArtAll]);
        assert_eq!(source.art_calls().len(), 4);
    }

    /// Criterion: below the reserve (or over the quota) the cover is refused and logged, nothing
    /// else is removed, and the run stops.
    #[test]
    fn no_room_refuses_logs_and_stops_the_run() {
        let mut t = Ident::new();
        let (ids, source) = identified(&mut t, 3);
        assert_eq!(t.covers().fetch(&ids[0], &mut &source), Cover::Stored);
        let kept = art_files(&t);
        let full = Arc::new(crate::art::tests::store_with(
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
        t.run_with(covers, &source, vec![Work::ArtAll]);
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
        assert_eq!(t.covers().fetch(&ids[0], &mut &source), Cover::Stored);
        let other = t.entry(&ids[1]).match_id().to_owned();
        let fixed = manage::fix_match(
            &t.shared,
            &t.tables,
            &t.w.art,
            &mut t.w.store,
            &ids[0],
            &Fix::Match(other),
        );
        assert_eq!(fixed, Ok(true));
        assert_eq!(token(&t, &ids[0]), "", "the old cover went");
        let work = t.take_work();
        assert_eq!(work, [Work::Art(vec![ids[0].clone()])]);
        let announced = t.run(&source, work);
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
        t.covers().fetch(&ids[0], &mut &source);
        source.covers.clear();
        t.covers().fetch(&ids[1], &mut &source);
        source.art_error = Some(Refusal::Unreachable);
        t.covers().fetch(&ids[2], &mut &source);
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
                covers.fetch(&id, &mut &source)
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

    /// RUY-1442 criterion: 403, 429 and 503 (`try-later`), as an unreachable server, stop the run
    /// (RUY-2196: with the second request) and nothing is remembered. A cover whose new connection
    /// ended without an answer is skipped until the next start, and the next one is asked.
    #[test]
    fn try_later_stops_the_run_and_a_lost_answer_only_skips() {
        let mut t = Ident::new();
        let (ids, mut source) = identified(&mut t, 3);
        source.art_error = Some(Refusal::TryLater);
        t.run(&source, vec![Work::ArtAll]);
        assert_eq!(source.art_calls().len(), 2);
        assert_eq!(t.covers().wanted().len(), 3, "nothing remembered");
        source.art_error = None;
        source.lost = Some("Game 0 (USA)".into());
        let mut covers = t.covers();
        let first = covers.fetch(&ids[0], &mut &source);
        assert_eq!(first, Cover::Skipped);
        assert_eq!(covers.wanted().len(), 2);
        assert_eq!(covers.fetch(&ids[0], &mut &source), Cover::NotWanted);
        assert!(!t.w.state.path().join(MISSED_FILE).exists());
        t.run(&source, vec![Work::ArtAll, Work::ArtAll]);
        assert_eq!(art_files(&t).len(), 2, "the run went on");
        let lost = source.art_calls();
        let lost = lost.iter().filter(|c| c.ends_with("Game 0 (USA)"));
        assert_eq!(lost.count(), 3, "once by each of the three services");
    }
}
