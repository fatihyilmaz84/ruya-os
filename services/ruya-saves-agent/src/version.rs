//! One version of one game (08 §3.2): every file reflinked into a new folder of the store, the sources
//! looked at again, the copies hashed, all of it flushed, the manifest written last. The hash is the
//! cost (`scripts/spikes/saves-agent/RESULTS.md` §5); the copies take no room until the game writes.

use std::collections::HashMap;
use std::io::{self, ErrorKind};

use ruya_fs::walk::{join, ScanSource as _};
use ruya_fs::Kind;
use ruya_play_format::sha256_hex;
use ruya_saves_format::files::Files;
use ruya_saves_format::limits::{profile_limit, MAX_KEPT, MAX_PICTURE, MAX_VERSION, MIN_FREE};
use ruya_saves_format::manifest::{Build, FileRecord, Manifest, Reason, SlotRecord, FORMAT};
use ruya_saves_format::slot::{self, Generation, Slot, SlotKind};

use crate::answer::{Made, Status};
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
    /// The bytes of the versions of the profile's other apps.
    pub others: u64,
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
        match e.kind() {
            ErrorKind::NotFound
            | ErrorKind::InvalidInput
            | ErrorKind::InvalidData
            | ErrorKind::NotADirectory => Stop::Changed,
            _ => Stop::io(e),
        }
    }

    fn io(e: io::Error) -> Stop {
        match e.kind() {
            ErrorKind::StorageFull | ErrorKind::QuotaExceeded => Stop::With(Status::NoSpace),
            _ => Stop::Failed(e),
        }
    }
}

/// The fingerprint of what a version would take: equal when nothing differs in path, size, times and
/// inode.
pub fn fingerprint(sources: &[Source]) -> String {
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
    newest(versions, game).is_none_or(|(_, m)| m.sources != fingerprint(&game.sources))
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
    if let Some((id, same)) = newest(versions, game) {
        if same.sources == fingerprint(&game.sources) {
            if by_the_player && !same.kept {
                // The copy the player asks for is there already: it is kept from now on.
                keep(store, wanted.app, versions, id).map_err(Stop::With)?;
                return Ok((Status::Ok, id.to_owned()));
            }
            return Ok((Status::Unchanged, id.to_owned()));
        }
    }
    if game.sources.is_empty() {
        // Slots there are, but no `slot.json` among them that can be read.
        return Err(Stop::With(Status::Damaged));
    }
    if by_the_player && !may_keep(versions, &game.game) {
        return Err(Stop::With(Status::KeptFull));
    }
    if matches!(wanted.reason, Reason::Played | Reason::Crashed) {
        has_room(store, game, versions, wanted, now)?;
    }
    let id = store::new_id(store).map_err(Stop::io)?;
    let made = fill(store, app, game, versions, wanted, now, &id);
    if made.is_err() {
        // Best effort: without a manifest it is no version, and the next run sweeps it. A manifest whose
        // write failed late may be there, so it goes first.
        let _ = store::remove(store, &id);
    }
    made.map(|()| (Status::Ok, id))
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

/// How many bytes are too many on the disk or in the profile's versions, when the app's take `own`.
pub fn over<S: Store>(store: &S, own: u64, others: u64) -> io::Result<u64> {
    let space = store.space()?;
    let above_limit = own
        .saturating_add(others)
        .saturating_sub(profile_limit(space.size));
    Ok(above_limit.max(MIN_FREE.saturating_sub(space.free)))
}

/// Whether an automatic version of `game` has room, once the count of §3.3 has cleared what it replaces.
fn has_room<S: Store>(
    store: &S,
    game: &Game,
    versions: &[Stored],
    wanted: &Wanted,
    now: &Now,
) -> Result<(), Stop> {
    let sizes = game.sources.iter().map(|s| s.size);
    let mut entries: Vec<Entry> = versions.iter().filter_map(Stored::entry).collect();
    entries.push(Entry {
        id: String::new(),
        game: game.game.clone(),
        n: store::next_n(versions),
        time: Some(now.time),
        reason: Some(wanted.reason),
        kept: false,
        all: false,
        bytes: sizes.fold(0, u64::saturating_add),
        slots: &[],
        left_out: &[],
    });
    let gone = retention::clear(&entries, now.known(), now.day, 0);
    let left = entries.iter().filter(|e| !gone.contains(&e.id));
    let own = left.fold(0u64, |sum, e| sum.saturating_add(e.bytes));
    match over(store, own, wanted.others).map_err(Stop::io)? {
        0 => Ok(()),
        _ => Err(Stop::With(Status::NoSpace)),
    }
}

/// Copies, checks and commits the version `id`.
fn fill<S: Store>(
    store: &S,
    app: &S::App,
    game: &Game,
    versions: &[Stored],
    wanted: &Wanted,
    now: &Now,
    id: &str,
) -> Result<(), Stop> {
    let to = store::folder_of(id);
    let mut modes = Vec::with_capacity(game.sources.len());
    for source in &game.sources {
        let at = source.at();
        let copied = store.copy(app, &at, &join(&to, &at), source.size);
        modes.push(copied.map_err(Stop::copy)?);
    }
    // The second look: the same files, none written, replaced, added or gone since the first. What it
    // sees is no older than every copy, so equal looks mean that the copies are of one moment.
    let after = look_again(app, wanted.app, game.game.as_deref(), now.clock);
    if after.is_none_or(|after| after.moving || after.unreadable || after.sources != game.sources) {
        return Err(Stop::Changed);
    }
    let mut manifest = Manifest {
        format: FORMAT,
        n: store::next_n(versions),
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
        sources: fingerprint(&game.sources),
        slots: Vec::new(),
        files: Vec::new(),
    };
    let copies = Copies {
        store,
        app,
        to: &to,
    };
    match &game.game {
        None => {
            for (source, mode) in game.sources.iter().zip(modes) {
                copies.file(&mut manifest, source, mode)?;
            }
        }
        Some(name) => {
            let taken = game.sources.iter().zip(modes);
            let taken: Taken = taken.map(|(s, mode)| (s.at(), (s.clone(), mode))).collect();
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
    let bytes = manifest.encode().ok_or(Stop::With(Status::TooLarge))?;
    store::commit(store, id, &bytes).map_err(Stop::io)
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
}

impl<S: Store> Copies<'_, S> {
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

    /// Hashes the copy of `source` and names it in the manifest.
    fn file(&self, manifest: &mut Manifest, source: &Source, mode: u32) -> Result<(), Stop> {
        let copy = join(self.to, &source.at());
        match self.store.hash(&copy, source.size).map_err(Stop::io)? {
            Some((sha256, size)) if size == source.size => {
                self.record(manifest, source, mode, sha256)
            }
            _ => Err(Stop::Changed),
        }
    }

    /// One slot: its `slot.json`, and the write in it that is whole, the last one or the one before. A slot
    /// without one is left out and its copies are removed.
    fn slot(
        &self,
        manifest: &mut Manifest,
        game: &str,
        live: &LiveSlot,
        taken: &Taken,
    ) -> Result<(), Stop> {
        let below = slot_folder(live.kind, game, &live.slot);
        let copy = join(self.to, &below);
        let mine = |file: &str| taken.get(&join(&below, file)).cloned();
        let left_out = |manifest: &mut Manifest| {
            manifest.slots_left_out.push(live.name());
            self.store.remove(&copy).map_err(Stop::io)
        };
        let (Ok(found), Some(json)) = (
            slot::read(self.store, &copy, live.kind),
            mine(slot::SLOT_JSON),
        ) else {
            return left_out(manifest);
        };
        let last = &found.current;
        let write = match mine(&last.data_name()) {
            Some(data) if last.is_whole(self.store, &copy, live.kind) => Write {
                of: last,
                previous: false,
                data,
                picture: mine(&last.picture_name()),
            },
            _ => match self.before(&found, live.kind, &below, &copy)? {
                Some(before) => before,
                None => return left_out(manifest),
            },
        };
        self.file(manifest, &json.0, json.1)?;
        // Its hash was compared with the one in slot.json: it is not read twice.
        let (data, mode) = &write.data;
        self.record(manifest, data, *mode, write.of.sha256.clone())?;
        if let Some((source, mode)) = write.picture {
            self.file(manifest, &source, mode)?;
        }
        let record = SlotRecord::new(live.kind, &live.slot, write.of, write.previous);
        manifest.slots.push(record);
        manifest.name_after([&found]);
        Ok(())
    }

    /// The write before the last one, copied in its place when it is whole.
    fn before<'s>(
        &self,
        found: &'s Slot,
        kind: SlotKind,
        below: &str,
        copy: &str,
    ) -> Result<Option<Write<'s>>, Stop> {
        let last = &found.current;
        for name in [last.data_name(), last.picture_name()] {
            self.store.remove(&join(copy, &name)).map_err(Stop::io)?;
        }
        let Some(of) = &found.previous else {
            return Ok(None);
        };
        let data = self.one(below, &of.data_name(), of.size)?;
        let Some(data) = data.filter(|_| of.is_whole(self.store, copy, kind)) else {
            return Ok(None);
        };
        let picture = match of.picture_in(self.app, below) {
            Some(name) => self.one(below, &name, MAX_PICTURE)?,
            None => None,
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
    fn one(&self, below: &str, name: &str, limit: u64) -> Result<Option<Copied>, Stop> {
        let at = join(below, name);
        let meta = self.app.stat(&at).ok();
        let Some(meta) = meta.filter(|m| m.kind == Kind::File && m.size <= limit) else {
            return Ok(None);
        };
        let copied = self.store.copy(self.app, &at, &join(self.to, &at), limit);
        match copied.map_err(Stop::copy) {
            Ok(mode) => Ok(Source::at_path(&at, &meta).map(|source| (source, mode))),
            Err(Stop::Changed) => Ok(None),
            Err(other) => Err(other),
        }
    }
}
