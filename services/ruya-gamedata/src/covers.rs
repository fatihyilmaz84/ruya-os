//! The picture fetch (ADR-048 A14 points 3 and 4, RUY-1797; A35 points 10 to 12, A40, RUY-1952):
//! one picture of an identified entry at a time, on the identification thread (`worker.rs`,
//! ADR-056), through the ROM fetch helper (`fetch.rs`, an [`ArtSource`]), stored by the art store
//! (`art.rs`).
//!
//! **What is fetched** ([`Covers::fetch`]): only for an identified entry (`Entry::identified`, a
//! system of its own), and only what [`Covers::wants`] says: its box art, and a picture behind it, the
//! snap or, once the snap is a remembered miss, the title picture. Never one it has or one whose
//! (system, match, kind) is a remembered miss. Asked by the matched row's **raw dat title**, read
//! from the system's kept table (`Tables::get`, then `Table::get(match)`), never by the entry's
//! `title`, which may be the player's own (FixMatch `title`) or an m3u set's shortened one. An entry
//! whose system has no kept table, or whose match is no row of it, gets no art and no fetch.
//! Nothing else about the collection is sent: the request is `art <system> <kind> <title>`, and the
//! helper puts the libretro system name, the kind's folder and that title into the URL it asks
//! raw.githubusercontent.com for. With the console-wide `artwork` setting off nothing is fetched (no
//! connection at all); the art stored before is still served.
//!
//! **What comes back.** A WebP that passed the wire's `MAX_WEBP` and `webp_header_ok`
//! (`fetch::fetch_art`, the one check) is stored under a new token (`ruya_ids::art_token_from` of
//! fresh random bytes; the store refuses the current one) when the store's precondition holds
//! under the art writer's lock ([`Covers::store`]): the entry still exists, its system and match
//! are still the ones the fetch used, and artwork is still on. So a Delete, a FixMatch, a SetSystem or artwork
//! turned off while a picture downloads leaves no file and no token. The room check comes first
//! (`art::room`: `art::ART_QUOTA` and `ruya_ids::ROM_RESERVE_BYTES`): refused and logged, nothing
//! evicted, and the run stops. A snap or title picture past their own quota is refused too, but only
//! they are not asked any more, until files were removed (`ArtStore::room_behind`).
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
//! that picture until the service's next start, and the run goes on.
//!
//! **The journal** names entry ids only, never a title.

use std::collections::HashSet;
use std::io;
use std::sync::Arc;

use ruya_ids::{ArtRole, ART_TOKEN_BYTES};
use ruya_romfetch_wire::reply::Refusal;
use ruya_romfetch_wire::request::ArtKind;
use ruya_systems::System;

use crate::art::{ArtStore, StoreError, Tokens};
use crate::changes::ChangedIds;
use crate::collection::Shared;
use crate::fetch::{ArtSource, FetchError, Later};
use crate::ident::Tables;
use crate::index::{Entry, Index};
use crate::missed::Missed;
use crate::schedule::Wanted;
use crate::settings::SettingsStore;

/// What became of one picture ([`Covers::fetch`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Cover {
    /// Stored: its entry's record changed (`EntriesChanged`, `schedule::News`).
    Stored,
    /// Not asked: no entry, unidentified, has it, a remembered miss, skipped before, no table or
    /// row, no room for a picture behind.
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
    /// It has none for a snap or title picture: none is asked until files were removed.
    FullBehind,
}

/// The random bytes of an art token (`fsio::random_bytes`; a fake in tests).
pub type TokenBytes = Box<dyn FnMut() -> io::Result<[u8; ART_TOKEN_BYTES]> + Send>;
/// Where the journal lines go (`eprintln!`; captured in tests).
pub type Log = Box<dyn Fn(&str) + Send>;

/// What one picture is asked by, read before its fetch.
struct Want {
    role: ArtRole,
    system: System,
    match_id: String,
    title: String,
}

/// The picture fetch of the identification thread (module docs).
pub struct Covers {
    shared: Arc<Shared>,
    tables: Arc<Tables>,
    settings: Arc<SettingsStore>,
    art: Arc<ArtStore>,
    missed: Arc<Missed>,
    /// The (system, match, role) asked in this run of the service without a usable answer: a broken
    /// reply, a connection that ended without one. Not asked again until its next start.
    skipped: HashSet<(String, String, ArtRole)>,
    random: TokenBytes,
    log: Log,
}

impl Covers {
    /// The kind the helper is asked for.
    fn kind(role: ArtRole) -> ArtKind {
        match role {
            ArtRole::Cover => ArtKind::Boxart,
            ArtRole::Snap => ArtKind::Snap,
            ArtRole::Title => ArtKind::Title,
        }
    }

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

    /// Every picture wanted now (`Work::ArtAll`). One read of the index; none with artwork off.
    pub fn wanted(&self) -> Vec<Wanted> {
        if !Covers::artwork_on(&self.settings) {
            return Vec::new();
        }
        self.listing(|index| index.all().iter().collect())
    }

    /// Those of the entries `ids`.
    pub fn listed(&self, ids: &[String]) -> Vec<Wanted> {
        self.listing(|index| ids.iter().filter_map(|id| index.get(id)).collect())
    }

    fn listing(&self, of: impl Fn(&Index) -> Vec<&Entry>) -> Vec<Wanted> {
        let behind = self.art.room_behind();
        let Ok(c) = self.shared.read() else {
            return Vec::new();
        };
        let (Ok(index), Ok(tokens)) = (c.index(), self.art.tokens()) else {
            return Vec::new();
        };
        let wants = |e| {
            let roles = self.wants(e, &tokens, behind);
            roles.map(move |role| Wanted::new(e, role))
        };
        of(index).into_iter().flat_map(wants).collect()
    }

    /// Those of the entries `ids` that the index has.
    pub fn there(&self, mut ids: ChangedIds) -> ChangedIds {
        let c = self.shared.read();
        let index = c.as_ref().ok().and_then(|c| c.index().ok());
        ids.retain(|id| index.is_some_and(|index| index.get(id).is_some()));
        ids
    }

    /// What is wanted of `e`, which has `tokens`: its cover, and one picture behind it unless there
    /// is no room for one (`behind`: `ArtStore::room_behind`, read before the collection's lock, as
    /// it may wait for the art writer).
    fn wants(&self, e: &Entry, tokens: &Tokens, behind: bool) -> impl Iterator<Item = ArtRole> {
        let has = |role| !tokens.of(&e.id, role).is_empty();
        let identified = e.identified() && !e.needs_system();
        let cover = identified && !has(ArtRole::Cover) && !self.answered(e, ArtRole::Cover);
        let behind = identified && behind && !has(ArtRole::Snap) && !has(ArtRole::Title);
        let behind = match () {
            () if !behind => None,
            () if !self.answered(e, ArtRole::Snap) => Some(ArtRole::Snap),
            () if self.missed(e, ArtRole::Snap) && !self.answered(e, ArtRole::Title) => {
                Some(ArtRole::Title)
            }
            () => None,
        };
        cover.then_some(ArtRole::Cover).into_iter().chain(behind)
    }

    /// Whether the `role` picture of `e`'s match does not exist.
    fn missed(&self, e: &Entry, role: ArtRole) -> bool {
        self.missed
            .contains(&e.system, e.match_id(), Covers::kind(role))
    }

    /// Whether the `role` picture of `e`'s match was asked before and is not to be asked again.
    fn answered(&self, e: &Entry, role: ArtRole) -> bool {
        let skipped = (e.system.clone(), e.match_id().to_owned(), role);
        self.missed(e, role) || self.skipped.contains(&skipped)
    }

    /// What the `role` picture of `id` is asked by, when it is wanted (module docs); the
    /// collection's lock is held for the entry only, the table read after it.
    fn want(&self, id: &str, role: ArtRole) -> Option<Want> {
        let behind = self.art.room_behind();
        let (system, match_id) = {
            let c = self.shared.read().ok()?;
            let e = c.index().ok()?.get(id)?;
            let tokens = self.art.tokens().ok()?;
            self.wants(e, &tokens, behind).find(|r| *r == role)?;
            let system = c.systems_file().get(&e.system).cloned()?;
            (system, e.match_id().to_owned())
        };
        let table = self.tables.get(&system.id)?;
        let title = table.get(&match_id)?.title.clone();
        Some(Want {
            role,
            system,
            match_id,
            title,
        })
    }

    /// Fetch and store the `role` picture of `id` through `source` (module docs): no lock is held while
    /// the source is asked.
    pub fn fetch(&mut self, id: &str, role: ArtRole, source: &mut impl ArtSource) -> Cover {
        if !Covers::artwork_on(&self.settings) {
            return Cover::Off;
        }
        let Some(want) = self.want(id, role) else {
            return Cover::NotWanted;
        };
        let kind = Covers::kind(role);
        match source.picture(&want.system, kind, &want.title) {
            Ok(bytes) => self.store(id, &want, &bytes),
            Err(FetchError::Refused(r @ (Refusal::NotFound | Refusal::BadImage))) => {
                self.missed.insert(&want.system.id, &want.match_id, kind);
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: {role}: the helper refused: {r}; not asked again"
                ));
                Cover::Missed
            }
            Err(e) => {
                if let Some(later) = e.later() {
                    (self.log)(&format!(
                        "ruya-gamedata: art: {id}: {role}: {e}; asked again later"
                    ));
                    return Cover::Later(later);
                }
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: {role}: {e}; skipped until the next start"
                ));
                self.skipped.insert((want.system.id, want.match_id, role));
                Cover::Skipped
            }
        }
    }

    /// The run ended or stopped: what it learned is on disk.
    pub fn end_run(&self) {
        self.missed.flush();
    }

    /// Store `bytes` as `id`'s picture under a new token. The precondition runs inside
    /// `ArtStore::store`, under the art writer's lock: artwork still on, then the entry read again
    /// under the collection's read lock (art writer -> collection, the service's lock order), its
    /// system and match still the fetch's. `Shared::job` is never taken.
    fn store(&mut self, id: &str, want: &Want, bytes: &[u8]) -> Cover {
        let role = want.role;
        let token = match (self.random)() {
            Ok(b) => ruya_ids::art_token_from(b),
            Err(e) => {
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: {role}: no random bytes for a token: {e}"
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
        match self.art.store(id, role, &token, bytes, may) {
            Ok(()) => {
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: {role}: stored, {} bytes",
                    bytes.len()
                ));
                Cover::Stored
            }
            Err(StoreError::Full(why)) => {
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: {role}: refused, no room ({why}); the art fetch stops until its next wake"
                ));
                Cover::Full
            }
            Err(StoreError::FullBehind(why)) => {
                (self.log)(&format!(
                    "ruya-gamedata: art: {id}: {role}: refused, no room ({why}); only covers are asked until files are removed"
                ));
                Cover::FullBehind
            }
            Err(e) => {
                (self.log)(&format!("ruya-gamedata: art: {id}: {role}: {e}"));
                Cover::Skipped
            }
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::art::tests::{store_with, COVER};
    use crate::art::{Quota, ART_QUOTA};
    use crate::collection::Work;
    use crate::fetch::tests::webp;
    use crate::ident::tests::{encode, row, FakeSource, Gate, Ident};
    use crate::manage::{self, Fix};
    use crate::missed::MISSED_FILE;
    use crate::settings::Setting;
    use crate::testsupport::changed;
    use std::collections::HashMap;
    use std::sync::mpsc;

    /// `n` NES entries imported and identified (rows "Game <i> (USA)"), and a helper that has a
    /// cover for each of them and nothing behind it ([`Ident::no_behind`]); their ids in the order
    /// imported.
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
        t.no_behind(&ids);
        (ids, source)
    }

    /// [`identified`], and the helper has a snap for each too.
    pub(crate) fn with_snaps(t: &mut Ident, n: usize) -> (Vec<String>, FakeSource) {
        let (ids, mut source) = identified(t, n);
        t.missed.clear();
        let snap = |i| (format!("snap Game {i} (USA)"), webp(200 + i));
        source.covers.extend((0..n).map(snap));
        (ids, source)
    }

    /// The roles `id` has a picture of.
    fn roles(t: &Ident, id: &str) -> Vec<ArtRole> {
        let tokens = t.w.art.tokens().unwrap();
        let has = |r: &ArtRole| !tokens.of(id, *r).is_empty();
        ArtRole::ALL.into_iter().filter(has).collect()
    }

    fn token(t: &Ident, id: &str) -> String {
        t.w.art.tokens().unwrap().of(id, COVER).to_owned()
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
        assert_eq!(
            covers.fetch(&unknown[0], COVER, &mut &source),
            Cover::NotWanted
        );
        assert!(
            source.art_calls().is_empty(),
            "an unidentified entry is never asked"
        );
        assert_eq!(covers.fetch(&ids[0], COVER, &mut &source), Cover::Stored);
        assert_eq!(
            source.art_calls(),
            ["art nes Game 0 (USA)"],
            "the row's title, boxart"
        );
        let file = ruya_ids::art_file_name(&ids[0], COVER, &token(&t, &ids[0])).unwrap();
        assert_eq!(
            std::fs::read(t.w.art_dir.path().join(file)).unwrap(),
            webp(100)
        );
        // Has art now: not asked again.
        assert_eq!(covers.fetch(&ids[0], COVER, &mut &source), Cover::NotWanted);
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
        assert_eq!(
            no_table.fetch(&ids[0], COVER, &mut &source),
            Cover::NotWanted
        );
        assert_eq!(source.art_calls().len(), 1, "no table, no fetch");
    }

    /// Criterion: artwork off means no fetch at all (0 calls, nothing listed as wanted), and the
    /// art stored before is still served.
    #[test]
    fn artwork_off_fetches_no_cover_and_keeps_serving_the_stored_one() {
        let mut t = Ident::new();
        let (ids, source) = identified(&mut t, 2);
        assert_eq!(
            t.covers().fetch(&ids[0], COVER, &mut &source),
            Cover::Stored
        );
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
        assert_eq!(
            t.covers().fetch(&ids[0], COVER, &mut &source),
            Cover::Missed
        );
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
        assert_eq!(covers.fetch(&ids[0], COVER, &mut &source), Cover::NotWanted);
        assert_eq!(source.art_calls().len(), 1, "not asked again");
        assert!(t.covers().wanted().iter().all(|w| w.id != ids[0]));
        let text = std::fs::read_to_string(t.w.state.path().join(MISSED_FILE)).unwrap();
        let sha1 = t.entry(&ids[1]).match_id().to_owned();
        let behind = [&sha, &sha1].map(|sha| format!("nes {sha} snap\nnes {sha} title\n"));
        let mut lines: Vec<String> = behind.concat().lines().map(str::to_owned).collect();
        lines.push(format!("nes {sha} boxart"));
        lines.sort();
        assert_eq!(
            text,
            format!("format 2\n{}\n", lines.join("\n")),
            "no title, no entry id"
        );
        // bad-image: remembered; unreachable and timeout: not.
        for (refusal, kept) in [
            (Refusal::Unreachable, false),
            (Refusal::Timeout, false),
            (Refusal::TryLater, false),
            (Refusal::BadImage, true),
        ] {
            source.art_error = Some(refusal);
            t.covers().fetch(&ids[1], COVER, &mut &source);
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
            fn picture(&mut self, _: &System, _: ArtKind, _: &str) -> Result<Vec<u8>, FetchError> {
                Err(FetchError::Wire(ruya_seqpacket::WireError(
                    "the body is not a WebP",
                )))
            }
            fn close(&mut self) {}
        }
        let mut t = Ident::new();
        let (ids, _) = identified(&mut t, 1);
        assert_eq!(
            t.covers().fetch(&ids[0], COVER, &mut Broken),
            Cover::Skipped
        );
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
        t.no_behind(&ids);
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
        assert_eq!(announced[0].changed.len(), 2, "the matches");
        assert_eq!(announced[1], changed(&ids), "one group, by title");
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
        assert_eq!(
            t.covers().fetch(&ids[0], COVER, &mut &source),
            Cover::Stored
        );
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
        let psx = t.import(&[psx]);
        t.no_behind(&psx);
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
        assert_eq!(
            t.covers().fetch(&ids[0], COVER, &mut &source),
            Cover::Stored
        );
        let kept = art_files(&t);
        let full = Arc::new(store_with(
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
        assert_eq!(
            t.covers().fetch(&ids[0], COVER, &mut &source),
            Cover::Stored
        );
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
        assert_eq!(announced, [changed(&ids[..1])]);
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
        t.covers().fetch(&ids[0], COVER, &mut &source);
        source.covers.clear();
        t.covers().fetch(&ids[1], COVER, &mut &source);
        source.art_error = Some(Refusal::Unreachable);
        t.covers().fetch(&ids[2], COVER, &mut &source);
        let lines = t.log.lock().unwrap().clone();
        assert_eq!(lines.len(), 3, "{lines:?}");
        for (line, id) in lines.iter().zip(&ids) {
            assert!(line.contains(id.as_str()), "{line}");
            assert!(!line.contains("Game") && !line.contains("USA"), "{line}");
        }
    }

    /// The fetch of the cover, and of the snap in another world, blocked mid-download while `race`
    /// runs on this thread: neither is stored.
    fn racing(race: impl Fn(&mut Ident, &str)) {
        for role in [ArtRole::Cover, ArtRole::Snap] {
            let mut t = Ident::new();
            let (done, id) = raced(&mut t, role, &race);
            assert_eq!(done, Cover::Skipped, "{role}");
            assert!(art_files(&t).is_empty(), "{role}");
            assert!(roles(&t, &id).is_empty(), "{role}");
        }
    }

    fn raced(t: &mut Ident, role: ArtRole, race: impl Fn(&mut Ident, &str)) -> (Cover, String) {
        let (ids, mut source) = with_snaps(t, 1);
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
                covers.fetch(&id, role, &mut &source)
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
        racing(|t, id| {
            let deleted = manage::delete(
                &t.shared,
                &mut t.w.fs,
                &crate::locations::tests::Drives::new(),
                &mut t.w.store,
                &t.w.art,
                &[id.to_owned()],
            );
            assert_eq!(deleted, Ok(vec![id.to_owned()]), "not busy");
        });
    }

    /// Race: a FixMatch to another row during the old row's download stores nothing (the old
    /// game's cover never lands on the new match).
    #[test]
    fn a_fix_match_during_a_fetch_leaves_no_file() {
        let other = row(b"another", "Other (USA)", "USA");
        racing(|t, id| {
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
    }

    /// Race: artwork turned off during a download stores nothing.
    #[test]
    fn artwork_off_during_a_fetch_leaves_no_file() {
        racing(|t, _| {
            t.settings.set(Setting::Artwork(false)).unwrap();
        });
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
        let first = covers.fetch(&ids[0], COVER, &mut &source);
        assert_eq!(first, Cover::Skipped);
        assert_eq!(covers.wanted().len(), 2);
        assert_eq!(covers.fetch(&ids[0], COVER, &mut &source), Cover::NotWanted);
        let text = std::fs::read_to_string(t.w.state.path().join(MISSED_FILE)).unwrap();
        assert!(!text.contains("boxart"), "{text}");
        t.run(&source, vec![Work::ArtAll, Work::ArtAll]);
        assert_eq!(art_files(&t).len(), 2, "the run went on");
        let lost = source.art_calls();
        let lost = lost.iter().filter(|c| c.ends_with("Game 0 (USA)"));
        assert_eq!(lost.count(), 3, "once by each of the three services");
    }

    /// RUY-1952 criterion: every cover before any snap, a title picture only once its snap is
    /// missed (also when another entry of the same match found that out), and never both stored.
    #[test]
    fn the_snaps_follow_the_covers_and_a_title_its_snaps_miss() {
        let mut t = Ident::new();
        let (ids, mut source) = with_snaps(&mut t, 4);
        // Game 3's entry shows Game 2 too.
        let other = t.entry(&ids[2]).match_id().to_owned();
        let fix = Fix::Match(other);
        let (store, art) = (&mut t.w.store, &t.w.art);
        manage::fix_match(&t.shared, &t.tables, art, store, &ids[3], &fix).unwrap();
        for n in [1, 2] {
            source.covers.remove(&format!("snap Game {n} (USA)"));
            let title = format!("title Game {n} (USA)");
            source.covers.insert(title, webp(300 + n));
        }
        // An entry without a cover gets its picture.
        source.covers.remove("Game 0 (USA)");
        t.run(&source, vec![Work::ArtAll]);
        let word = |c: &String| c.trim_start_matches("art nes ").replace(" (USA)", "");
        let asked: Vec<String> = source.art_calls().iter().map(word).collect();
        let covers = ["Game 0", "Game 1", "Game 2", "Game 2"];
        assert_eq!(asked[..4], covers);
        let behind = ["snap Game 0", "snap Game 1", "title Game 1"];
        assert_eq!(asked[4..7], behind);
        assert_eq!(asked[7..], ["snap Game 2", "title Game 2", "title Game 2"]);
        assert_eq!(roles(&t, &ids[0]), [ArtRole::Snap]);
        for id in &ids[1..] {
            assert_eq!(roles(&t, id), [ArtRole::Cover, ArtRole::Title]);
        }
        t.run(&source, vec![Work::ArtAll]);
        assert_eq!(source.art_calls().len(), asked.len(), "nothing more");
        assert!(t.covers().wanted().is_empty());
    }

    /// A snap that failed for now, or whose answer was of no use, says nothing about the title
    /// picture: it is not asked.
    #[test]
    fn a_snap_that_failed_for_now_brings_no_title() {
        let mut t = Ident::new();
        let (ids, mut source) = with_snaps(&mut t, 2);
        source.bad = vec!["snap Game 0 (USA)".into()];
        source.lost = Some("snap Game 1 (USA)".into());
        t.run(&source, vec![Work::ArtAll]);
        let calls = source.art_calls();
        assert_eq!(calls.len(), 4, "{calls:?}");
        assert!(!calls.iter().any(|c| c.contains("title")), "{calls:?}");
        // Nor at a later try of the same service.
        let mut covers = t.covers();
        let mut fetch = |id: &str| covers.fetch(id, ArtRole::Snap, &mut &source);
        assert!(matches!(fetch(&ids[0]), Cover::Later(_)));
        assert_eq!(fetch(&ids[1]), Cover::Skipped);
        let wanted = covers.wanted();
        assert_eq!(wanted, [Wanted::new(&t.entry(&ids[0]), ArtRole::Snap)]);
    }

    /// RUY-1952 criterion (A40 point 3): a snap past its quota is refused and no other is asked, the
    /// covers are stored, one set aside at the next try, until files are removed.
    #[test]
    fn no_room_for_a_snap_stops_the_snaps_only() {
        let mut t = Ident::new();
        let (ids, mut source) = with_snaps(&mut t, 3);
        // Room for the covers (100 to 102 bytes), and one snap (200 to 202).
        let quota = Quota {
            all: 100_000,
            behind: 600,
        };
        let free = Box::new(|| Ok(u64::MAX));
        t.w.art = Arc::new(store_with(t.w.art_dir.path(), quota, free));
        t.w.art.load();
        // Game 1's cover fails first and arrives at the next try; the request drawn is a cover.
        source.unreachable = Some(Box::new(|n| n == 2));
        t.time.run_for(std::time::Duration::from_secs(20 * 60));
        t.run(&source, vec![Work::ArtAll]);
        let snaps = |s: &FakeSource| {
            let calls = s.art_calls();
            calls.iter().filter(|c| c.contains("snap")).count()
        };
        assert_eq!(snaps(&source), 2, "one stored, one refused");
        assert_eq!(roles(&t, &ids[0]), [ArtRole::Cover, ArtRole::Snap]);
        for id in &ids[1..] {
            assert_eq!(roles(&t, id), [ArtRole::Cover]);
        }
        assert!(t.covers().wanted().is_empty(), "no snap while it is full");
        let lines = t.log.lock().unwrap().clone();
        assert!(lines.iter().any(|l| l.contains("snap: refused, no room")));
        // The first game goes: there is room for one again.
        t.w.art.remove(&ids[..1]).unwrap();
        t.run(&source, vec![Work::Art(ids[1..2].to_vec())]);
        assert_eq!(snaps(&source), 3);
        assert_eq!(roles(&t, &ids[1]), [ArtRole::Cover, ArtRole::Snap]);
    }
}
