//! One version of one game (08 §3.2): every file reflinked into a new folder of the store, the sources
//! looked at again, the copies hashed, all of it flushed, the manifest written last. The hash is the
//! cost (`scripts/spikes/saves-agent/RESULTS.md` §5); the copies take no room until the game writes.

use std::collections::{BTreeSet, HashMap};
use std::io::{self, ErrorKind};

use ruya_fs::walk::{join, ScanSource as _};
use ruya_fs::Kind;
use ruya_play_format::sha256_hex;
use ruya_saves_format::answer::{Made, Status};
use ruya_saves_format::files::{is_no_file, Files};
use ruya_saves_format::limits::{MAX_KEPT, MAX_PICTURE, MAX_VERSION, MIN_FREE};
use ruya_saves_format::manifest::{Build, FileRecord, Found, Manifest, Reason, SlotRecord, FORMAT};
use ruya_saves_format::slot::{self, Generation, Slot, SlotKind};

use crate::live::{look_at, slot_folder, Clock, Game, LiveSlot, Source};
use crate::retention::{self, Entry};
use crate::store::{self, NotMarked, Store, Stored};

/// The moment of a run and what it means here.
pub struct Now<'a> {
    /// Seconds since 1970, the console's clock.
    pub time: i64,
    /// Whether that is right: the console's clock is synchronised.
    pub trusted: bool,
    /// The local day of a time.
    pub day: &'a dyn Fn(i64) -> i64,
    pub clock: Clock<'a>,
}

impl Now<'_> {
    /// The present, when the clock can be believed.
    pub fn known(&self) -> Option<i64> {
        self.trusted.then_some(self.time)
    }
}

/// What a version is made for.
pub struct Wanted<'a> {
    pub app: &'a str,
    pub reason: Reason,
    pub build: &'a Build,
    /// The bytes all versions of the app may have.
    pub room: u64,
    /// The versions this run made before.
    pub made: &'a BTreeSet<String>,
}

impl Wanted<'_> {
    /// The console makes it by itself: the room and a low disk stop it.
    fn is_automatic(&self) -> bool {
        matches!(
            self.reason,
            Reason::Played | Reason::Crashed | Reason::Found
        )
    }
}

/// Why no version was made.
#[derive(Debug)]
enum Stop {
    /// The files are not those that were looked at.
    Changed,
    With(Status),
    Failed(io::Error),
}

impl Stop {
    /// An error of a copy. The app's folder is the app's: a file that is gone, a link in its place or one
    /// that grew is a change; anything else is the disk's.
    fn copy(e: io::Error) -> Stop {
        match is_no_file(&e) {
            true => Stop::Changed,
            false => Stop::io(e),
        }
    }

    fn io(e: io::Error) -> Stop {
        match e.kind() {
            ErrorKind::StorageFull | ErrorKind::QuotaExceeded => Stop::With(Status::NoSpace),
            _ => Stop::Failed(e),
        }
    }
}

/// The files that could not be read while a version was made, by their place in the app's folder.
type Unread = BTreeSet<String>;

/// The fingerprint of what a version would take: equal when nothing differs in path, size, times and
/// inode. With the files that could not be read, so that the same files are looked at again: the next
/// time they may be.
fn fingerprint(sources: &[Source], unread: &Unread) -> String {
    let mut text = String::new();
    for s in sources {
        text.push_str(&format!(
            "{}\0{}\0{}\0{}\0{}\n",
            s.at(),
            s.size,
            s.modified,
            s.changed,
            s.ino
        ));
    }
    for at in unread {
        text.push_str(&format!("{at}\0unread\n"));
    }
    sha256_hex(text.as_bytes())
}

/// The newest version of `game` that holds what the game had, not only what the player deleted.
fn newest<'a>(versions: &'a [Stored], game: &Game) -> Option<(&'a str, &'a Manifest)> {
    let of_game = |v: &'a Stored| Some((v.id.as_str(), v.manifest()?));
    versions
        .iter()
        .filter_map(of_game)
        .find(|(_, m)| m.game == game.game && m.reason != Reason::Deleted)
}

/// Whether anything of `game` differs from its newest version.
pub fn is_changed(versions: &[Stored], game: &Game) -> bool {
    newest(versions, game).is_none_or(|(_, m)| m.sources != seen_now(game))
}

/// The fingerprint of `game` as it was found, all of it readable for all that is known.
fn seen_now(game: &Game) -> String {
    fingerprint(&game.sources, &Unread::new())
}

/// Makes a version of `game`, as it was found. When its files change meanwhile it is read once more.
pub fn make<S: Store>(
    store: &S,
    app: &S::App,
    game: Game,
    versions: &[Stored],
    wanted: &Wanted,
    now: &Now,
) -> Made {
    let name = game.game.clone();
    let mut again = Some(game);
    let mut result = Err(Stop::Changed);
    for _ in 0..2 {
        let found = again
            .take()
            .or_else(|| look_again(app, wanted.app, name.as_deref(), now.clock));
        result = match found {
            Some(game) => attempt(store, app, &game, versions, wanted, now),
            None => Err(Stop::With(Status::Empty)),
        };
        if !matches!(result, Err(Stop::Changed)) {
            break;
        }
    }
    let (status, version) = match result {
        Ok((status, id)) => (status, Some(id)),
        Err(Stop::Changed) => (Status::Changed, None),
        Err(Stop::With(status)) => (status, None),
        Err(Stop::Failed(e)) => {
            // The message may hold a name of the app's: escaped, it is one line of plain text.
            eprintln!("ruya-saves-agent: {}: {:?}", wanted.app, e.to_string());
            (Status::Failed, None)
        }
    };
    Made {
        game: name,
        status,
        version,
    }
}

fn look_again<F: Files>(app: &F, id: &str, game: Option<&str>, clock: Clock) -> Option<Game> {
    look_at(app, id, game, clock).games.pop()
}

fn attempt<S: Store>(
    store: &S,
    app: &S::App,
    game: &Game,
    versions: &[Stored],
    wanted: &Wanted,
    now: &Now,
) -> Result<(Status, String), Stop> {
    let by_the_player = wanted.reason == Reason::Kept;
    if game.moving {
        return Err(Stop::Changed);
    }
    // A version without the slots that were not seen would say that the player removed them.
    if game.unreadable {
        return Err(Stop::With(Status::Unreadable));
    }
    if game.too_large {
        return Err(Stop::With(Status::TooLarge));
    }
    if !is_changed(versions, game) {
        return unchanged(store, game, versions, wanted);
    }
    if game.sources.is_empty() {
        // Slots there are, but no `slot.json` among them that can be read.
        return Err(Stop::With(Status::Damaged));
    }
    if by_the_player && !may_keep(versions, &game.game) {
        return Err(Stop::With(Status::KeptFull));
    }
    if wanted.is_automatic() {
        if is_low(store).map_err(Stop::io)? {
            return Err(Stop::With(Status::NoSpace));
        }
        let entries: Vec<Entry> = versions.iter().filter_map(Stored::entry).collect();
        let unread = store::unread(versions);
        let plan = retention::plan(&entries, unread, now.known(), now.day, wanted.made);
        if plan.stays_beside_any() > wanted.room {
            // Whatever the copies turn out to be: they need not be made.
            return Err(Stop::With(Status::SavesFull));
        }
    }
    let (n, id) = store::new_version(store, versions).map_err(Stop::io)?;
    let made = fill(store, app, game, versions, wanted, now, (n, &id));
    if !matches!(made, Ok(Filled::Whole)) {
        // Best effort: without a manifest it is no version, and the next run sweeps it. A manifest whose
        // write failed late may be there, so it goes first.
        let _ = store::remove(store, &id);
    }
    match made? {
        Filled::Whole => Ok((Status::Ok, id)),
        Filled::Same => unchanged(store, game, versions, wanted),
    }
}

/// The newest version of `game` holds what there is. The copy the player asks for is there already: it is
/// kept from now on.
fn unchanged<S: Store>(
    store: &S,
    game: &Game,
    versions: &[Stored],
    wanted: &Wanted,
) -> Result<(Status, String), Stop> {
    let Some((id, same)) = newest(versions, game) else {
        return Err(Stop::Changed);
    };
    if wanted.reason != Reason::Kept || same.kept {
        return Ok((Status::Unchanged, id.to_owned()));
    }
    keep(store, wanted.app, versions, id).map_err(Stop::With)?;
    Ok((Status::Ok, id.to_owned()))
}

/// Whether the player may keep one more version of `game`.
fn may_keep(versions: &[Stored], game: &Option<String>) -> bool {
    let entries = versions.iter().filter_map(Stored::entry);
    entries.filter(|e| e.kept && e.game == *game).count() < MAX_KEPT
}

/// The player keeps the version `id`.
pub fn keep<S: Store>(store: &S, app: &str, versions: &[Stored], id: &str) -> Result<(), Status> {
    let entry = versions.iter().find(|v| v.id == id).and_then(Stored::entry);
    if entry.is_some_and(|e| !e.kept && !may_keep(versions, &e.game)) {
        return Err(Status::KeptFull);
    }
    mark(store, app, id, true)
}

/// Marks the version `id` as kept, or no longer. One no longer kept is counted from the next run on, so
/// that the player can take it back.
pub fn mark<S: Store>(store: &S, app: &str, id: &str, kept: bool) -> Result<(), Status> {
    store::mark(store, app, id, |manifest| manifest.kept = kept).map_err(|e| match e {
        NotMarked::Missing => Status::NotFound,
        NotMarked::Newer => Status::Unsupported,
        NotMarked::Damaged => Status::Damaged,
        NotMarked::Io(e) => {
            eprintln!("ruya-saves-agent: {app}: {id}: {:?}", e.to_string());
            Status::Failed
        }
    })
}

/// Whether the disk has too little free for an automatic version. Then none is cleared for the count or the room
/// either: the old versions share their bytes with the app's files, so that may free nothing.
pub fn is_low<S: Store>(store: &S) -> io::Result<bool> {
    Ok(store.space()?.free < MIN_FREE)
}

/// Whether the new version `one` fits in the app's room beside what is never cleared then: as if it were there
/// already, so that it takes the place of the newest good one before it.
fn has_room(versions: &[Stored], one: &Stored, wanted: &Wanted, now: &Now) -> bool {
    let entries: Vec<Entry> = (versions.iter().chain([one]))
        .filter_map(Stored::entry)
        .collect();
    let mut made = wanted.made.clone();
    made.insert(one.id.clone());
    let unread = store::unread(versions);
    retention::plan(&entries, unread, now.known(), now.day, &made).stays() <= wanted.room
}

/// What became of the copies of a version.
enum Filled {
    /// A version.
    Whole,
    /// Nothing: the newest version has all of them, and what could not be read then cannot be now.
    Same,
}

/// Copies, checks and commits the version `id`.
fn fill<S: Store>(
    store: &S,
    app: &S::App,
    game: &Game,
    versions: &[Stored],
    wanted: &Wanted,
    now: &Now,
    (n, id): (u64, &str),
) -> Result<Filled, Stop> {
    let to = store::folder_of(id);
    let mut copies = Copies {
        store,
        app,
        to: &to,
        unread: Unread::new(),
    };
    let mut taken = Taken::new();
    for source in &game.sources {
        let at = source.at();
        match copies.copy(&at, source.size)? {
            Some(mode) => taken.insert(at, (source.clone(), mode)),
            // A block is never copied in part.
            None if game.game.is_none() => return Err(Stop::With(Status::Unreadable)),
            None => None,
        };
    }
    // The second look: the same files, none written, replaced, added or gone since the first. What it
    // sees is no older than every copy, so equal looks mean that the copies are of one moment.
    let after = look_again(app, wanted.app, game.game.as_deref(), now.clock);
    if after.is_none_or(|after| after.moving || after.unreadable || after.sources != game.sources) {
        return Err(Stop::Changed);
    }
    let mut manifest = Manifest {
        format: FORMAT,
        n,
        app: wanted.app.to_owned(),
        game: game.game.clone(),
        title: None,
        system: None,
        // A delete is counted from its time, so it gets none that may be wrong.
        time: now
            .known()
            .or((wanted.reason != Reason::Deleted).then_some(now.time)),
        reason: wanted.reason,
        kept: wanted.reason == Reason::Kept,
        all: false,
        build: wanted.build.clone(),
        bytes: 0,
        states_left_out: game.states_left_out,
        slots_left_out: game.more_slots.clone(),
        sources: String::new(),
        slots: Vec::new(),
        files: Vec::new(),
    };
    match &game.game {
        None => {
            for (source, mode) in game.sources.iter().filter_map(|s| taken.get(&s.at())) {
                if !copies.file(&mut manifest, source, *mode)? {
                    return Err(Stop::With(Status::Unreadable));
                }
            }
        }
        Some(name) => {
            let kinds = |s: &&LiveSlot| s.kind == SlotKind::Save || !game.states_left_out;
            for slot in &game.slots {
                match kinds(&slot) {
                    true => copies.slot(&mut manifest, name, slot, &taken)?,
                    false => manifest.slots_left_out.push(slot.name()),
                }
            }
            if manifest.slots.is_empty() {
                return Err(Stop::With(Status::Damaged));
            }
        }
    }
    manifest.sources = fingerprint(&game.sources, &copies.unread);
    if newest(versions, game).is_some_and(|(_, m)| m.sources == manifest.sources) {
        return Ok(Filled::Same);
    }
    let bytes = manifest.encode().ok_or(Stop::With(Status::TooLarge))?;
    let one = Stored {
        id: id.to_owned(),
        n,
        found: Found::Version(Box::new(manifest)),
    };
    if wanted.is_automatic() && !has_room(versions, &one, wanted, now) {
        return Err(Stop::With(Status::SavesFull));
    }
    store::commit(store, id, &bytes).map_err(Stop::io)?;
    Ok(Filled::Whole)
}

/// A copied file: what its source was, and its permission bits.
type Copied = (Source, u32);
/// The copied files by their place below the version's folder.
type Taken = HashMap<String, Copied>;

/// The one write of a slot that goes into a version.
struct Write<'a> {
    of: &'a Generation,
    /// It is the one before the last, which is damaged.
    previous: bool,
    data: Copied,
    picture: Option<Copied>,
}

/// The copies of a version that is being made: from here on they are judged, not the app's files.
struct Copies<'a, S: Store> {
    store: &'a S,
    app: &'a S::App,
    /// The version's folder.
    to: &'a str,
    unread: Unread,
}

impl<S: Store> Copies<'_, S> {
    /// Copies the file `at` of the app. `None` when it is the app's file that cannot be read, and not the
    /// store that cannot be written: that costs its slot alone, never the game's others.
    fn copy(&mut self, at: &str, limit: u64) -> Result<Option<u32>, Stop> {
        let to = join(self.to, at);
        let failed = match self.store.copy(self.app, at, &to, limit) {
            Ok(mode) => return Ok(Some(mode)),
            Err(e) => match Stop::copy(e) {
                Stop::Failed(e) => e,
                stop => return Err(stop),
            },
        };
        // The error does not say whose it is, so the file is read alone.
        match self.app.hash(at, limit) {
            Ok(_) => Err(Stop::Failed(failed)),
            Err(e) if is_no_file(&e) => Err(Stop::Changed),
            Err(e) => {
                self.cannot_read(at, &e);
                // The copy may have ended in the middle.
                self.store.remove(&to).map_err(Stop::io)?;
                Ok(None)
            }
        }
    }

    fn cannot_read(&mut self, at: &str, e: &dyn std::fmt::Display) {
        eprintln!(
            "ruya-saves-agent: {at:?} cannot be read: {:?}",
            e.to_string()
        );
        self.unread.insert(at.to_owned());
    }

    /// Names a copy in the manifest.
    fn record(
        &self,
        manifest: &mut Manifest,
        source: &Source,
        mode: u32,
        sha256: String,
    ) -> Result<(), Stop> {
        manifest.bytes = manifest.bytes.saturating_add(source.size);
        if manifest.bytes > MAX_VERSION {
            return Err(Stop::With(Status::TooLarge));
        }
        manifest.files.push(FileRecord {
            root: source.root,
            path: source.path.clone(),
            size: source.size,
            sha256,
            mode,
            modified: source.modified,
        });
        Ok(())
    }

    /// Hashes the copy of `source` and names it in the manifest; `false` when it cannot be read (a reflink
    /// is the same bytes on the disk as the app's file).
    fn file(&mut self, manifest: &mut Manifest, source: &Source, mode: u32) -> Result<bool, Stop> {
        let at = source.at();
        match self.store.hash(&join(self.to, &at), source.size) {
            Ok(Some((sha256, size))) if size == source.size => {
                self.record(manifest, source, mode, sha256)?;
                Ok(true)
            }
            Ok(_) => Err(Stop::Changed),
            Err(e) => {
                self.cannot_read(&at, &e);
                Ok(false)
            }
        }
    }

    /// Whether the copied data of the write `of` in the slot folder `below` is whole.
    fn is_whole(&mut self, of: &Generation, below: &str, kind: SlotKind) -> bool {
        let whole = of.is_whole(self.store, &join(self.to, below), kind);
        whole.unwrap_or_else(|e| {
            self.cannot_read(&join(below, &of.data_name()), &e);
            false
        })
    }

    /// One slot: its `slot.json`, and the write in it that is whole, the last one or the one before. A slot
    /// without one is left out and its copies are removed.
    fn slot(
        &mut self,
        manifest: &mut Manifest,
        game: &str,
        live: &LiveSlot,
        taken: &Taken,
    ) -> Result<(), Stop> {
        let below = slot_folder(live.kind, game, &live.slot);
        let copy = join(self.to, &below);
        let mine = |file: &str| taken.get(&join(&below, file)).cloned();
        let store = self.store;
        let left_out = |manifest: &mut Manifest| {
            manifest.slots_left_out.push(live.name());
            store.remove(&copy).map_err(Stop::io)
        };
        let Some(json) = mine(slot::SLOT_JSON) else {
            return left_out(manifest);
        };
        let found = match slot::read(store, &copy, live.kind) {
            Ok(found) => found,
            Err(fault) => {
                // The same file was a sound one when the app's folder was looked at.
                self.cannot_read(&json.0.at(), &format!("{fault:?}"));
                return left_out(manifest);
            }
        };
        let last = &found.current;
        let write = match mine(&last.data_name()) {
            Some(data) if self.is_whole(last, &below, live.kind) => Write {
                of: last,
                previous: false,
                data,
                picture: mine(&last.picture_name()),
            },
            _ => match self.before(&found, live.kind, &below)? {
                Some(before) => before,
                None => return left_out(manifest),
            },
        };
        if !self.file(manifest, &json.0, json.1)? {
            return left_out(manifest);
        }
        // Its hash was compared with the one in slot.json: it is not read twice.
        let (data, mode) = &write.data;
        self.record(manifest, data, *mode, write.of.sha256.clone())?;
        if let Some((source, mode)) = write.picture {
            if !self.file(manifest, &source, mode)? {
                // A save without its picture is a whole save.
                let picture = join(self.to, &source.at());
                store.remove(&picture).map_err(Stop::io)?;
            }
        }
        let record = SlotRecord::new(live.kind, &live.slot, write.of, write.previous);
        manifest.slots.push(record);
        manifest.name_after([&found]);
        Ok(())
    }

    /// The write before the last one, copied in its place when it is whole.
    fn before<'s>(
        &mut self,
        found: &'s Slot,
        kind: SlotKind,
        below: &str,
    ) -> Result<Option<Write<'s>>, Stop> {
        let last = &found.current;
        for name in [last.data_name(), last.picture_name()] {
            let copy = join(self.to, &join(below, &name));
            self.store.remove(&copy).map_err(Stop::io)?;
        }
        let Some(of) = &found.previous else {
            return Ok(None);
        };
        let data = self.one(below, &of.data_name(), of.size)?;
        let Some(data) = data.filter(|_| self.is_whole(of, below, kind)) else {
            return Ok(None);
        };
        let picture = match of.picture {
            true => self.one(below, &of.picture_name(), MAX_PICTURE)?,
            false => None,
        };
        Ok(Some(Write {
            of,
            previous: true,
            data,
            picture,
        }))
    }

    /// Copies one more file of the slot folder `below`; `None` when it is not a file of at most `limit`
    /// bytes. (Data of a wrong size fails its check.)
    fn one(&mut self, below: &str, name: &str, limit: u64) -> Result<Option<Copied>, Stop> {
        let at = join(below, name);
        let meta = match self.app.stat(&at) {
            Ok(meta) if meta.kind == Kind::File && meta.size <= limit => meta,
            Ok(_) => return Ok(None),
            Err(e) => {
                if !matches!(self.app.kind(&at), Ok(None)) {
                    self.cannot_read(&at, &e);
                }
                return Ok(None);
            }
        };
        match self.copy(&at, limit) {
            Ok(mode) => Ok(mode.and_then(|mode| Some((Source::at_path(&at, &meta)?, mode)))),
            Err(Stop::Changed) => {
                let copy = join(self.to, &at);
                self.store.remove(&copy).map_err(Stop::io)?;
                Ok(None)
            }
            Err(other) => Err(other),
        }
    }
}
