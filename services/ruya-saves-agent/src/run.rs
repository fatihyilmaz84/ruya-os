//! The verbs (08 §3.1 to §3.3): `list` over every app of the profile, and the ones that write to the
//! store of one app.

use std::collections::BTreeSet;
use std::io;

use serde::Serialize;

use ruya_flatpak::valid_session_app_id;
use ruya_fs::Space;
use ruya_saves_format::answer::{App, Done, End, LeftOut, Made, Status, MAX_LIST};
use ruya_saves_format::files::Files;
use ruya_saves_format::limits::profile_limit;
use ruya_saves_format::manifest::Build;
use ruya_saves_format::request::{Asked, Request};

use crate::answer::{game_line, version_lines};
use crate::live::{look, look_at, Clock, Live};
use crate::retention::{self, Entry};
use crate::store::{self, NotMarked, Seen, Store, Stored, FULL, JOURNAL_JSON};
use crate::version::{is_changed, is_low, keep, make, mark, Now, Wanted};

/// The folder that holds one folder for each app: `~/.var/app`, or all the stores.
pub trait Apps {
    type Folder: Files;

    /// The names in it, and whether that is all of them; none when the folder is not there.
    fn names(&self) -> io::Result<(Vec<String>, bool)>;
    /// The disk they are on; `None` when the folder is not there.
    fn space(&self) -> io::Result<Option<Space>>;
    /// The folder of `app`; `None` when it has none. A link in its place is an error.
    fn open(&self, app: &str) -> io::Result<Option<Self::Folder>>;
}

/// Where the lines of an answer go.
pub type Out<'a> = &'a mut dyn FnMut(&str) -> io::Result<()>;

/// What an app's versions take ([`App`]).
#[derive(Clone, Copy, Default)]
struct Room {
    bytes: u64,
    stays: u64,
    full: bool,
}

/// More than the last line of a `list` takes.
const END_BYTES: usize = 1 << 10;

fn print(out: Out, line: &impl Serialize) -> io::Result<()> {
    out(&serde_json::to_string(line)?)
}

/// Answers with a status alone: there is no store to look at.
pub fn refuse(status: Status, out: Out) -> io::Result<()> {
    let written = Written::from(status);
    let nothing = LeftOut::default();
    print(out, &done(written, &[], Room::default(), nothing))
}

/// Answers with a status and the versions that are in the store.
pub fn stop<S: Store>(status: Status, id: &str, store: &S, now: &Now, out: Out) -> io::Result<()> {
    let mut left_out = LeftOut::default();
    let versions = match store::versions(store, id) {
        Ok((versions, seen)) => {
            seen.tell(&mut left_out);
            versions
        }
        Err(_) => {
            left_out.unreadable = true;
            Vec::new()
        }
    };
    let room = room(store, &versions, now.known(), now.day);
    print(out, &done(status.into(), &versions, room, left_out))
}

/// What `versions`, all of the store's, take. Without the present `now` every deleted save stays.
fn room<F: Files>(
    store: &F,
    versions: &[Stored],
    now: Option<i64>,
    day: &dyn Fn(i64) -> i64,
) -> Room {
    let entries: Vec<Entry> = versions.iter().filter_map(Stored::entry).collect();
    let unread = store::unread(versions);
    Room {
        bytes: retention::sum(&entries),
        stays: retention::plan(&entries, unread, now, day, &BTreeSet::new()).stays(),
        full: store::is_full(store),
    }
}

fn done(written: Written, versions: &[Stored], room: Room, left_out: LeftOut) -> Done<'_> {
    Done {
        status: written.status,
        made: written.made,
        cleared: written.cleared,
        versions: version_lines(versions),
        bytes: room.bytes,
        stays: room.stays,
        full: room.full,
        full_new: written.full_new,
        left_out,
    }
}

/// The lines of a `list`, no more together than its reader takes. When they are, the longest is told in short, then
/// the next one: an app that says very much loses its own list and never another's.
pub(crate) struct Lines {
    max: usize,
    pub(crate) bytes: usize,
    /// Each with its short form.
    pub(crate) lines: Vec<(String, String)>,
}

impl Lines {
    pub(crate) fn new(max: usize) -> Lines {
        Lines {
            max,
            bytes: 0,
            lines: Vec::new(),
        }
    }

    pub(crate) fn add(&mut self, app: App<'_>) -> io::Result<()> {
        let line = serde_json::to_string(&app)?;
        let short = App {
            games: Vec::new(),
            versions: Vec::new(),
            left_out: LeftOut {
                games: app.left_out.games || !app.games.is_empty(),
                versions: app.left_out.versions || !app.versions.is_empty(),
                ..app.left_out
            },
            ..app
        };
        self.bytes += line.len() + 1;
        self.lines.push((line, serde_json::to_string(&short)?));
        while self.bytes > self.max {
            let longest = self.lines.iter_mut().max_by_key(|(line, _)| line.len());
            let Some((line, short)) = longest.filter(|(line, short)| short.len() < line.len())
            else {
                break;
            };
            self.bytes -= line.len() - short.len();
            *line = std::mem::take(short);
        }
        Ok(())
    }
}

/// `list`: one line for each app that has saves, versions or a journal, then the end. One app at a time
/// is looked at, each under its own limits, so none takes the place of another. Nothing of an
/// app in `skip` is opened.
pub fn list(
    apps: &impl Apps,
    stores: &impl Apps,
    skip: &[String],
    clock: Clock,
    out: Out,
) -> io::Result<()> {
    let mut left_out = false;
    let mut ids = Vec::new();
    for names in [apps.names(), stores.names()] {
        match names {
            Ok((names, all)) => {
                left_out |= !all;
                ids.extend(
                    names
                        .into_iter()
                        .filter(|id| valid_session_app_id(id) && !skip.contains(id)),
                );
            }
            Err(e) => {
                eprintln!("ruya-saves-agent: list: {:?}", e.to_string());
                left_out = true;
            }
        }
    }
    ids.sort();
    ids.dedup();
    let mut lines = Lines::new(MAX_LIST - END_BYTES);
    for id in &ids {
        list_app(id, apps, stores, clock, &mut lines)?;
    }
    for (line, _) in &lines.lines {
        out(line)?;
    }
    let end = End {
        end: true,
        apps: lines.lines.len(),
        left_out,
        limit: limit(stores).or_else(|| limit(apps)),
    };
    print(out, &end)
}

/// What all versions of a profile may take on the disk of these folders, when there are any.
fn limit(folders: &impl Apps) -> Option<u64> {
    match folders.space() {
        Ok(space) => space.map(|space| profile_limit(space.size)),
        Err(e) => {
            eprintln!("ruya-saves-agent: list: the disk: {:?}", e.to_string());
            None
        }
    }
}

/// Adds the line of one app, when it has anything to tell.
fn list_app(
    id: &str,
    apps: &impl Apps,
    stores: &impl Apps,
    clock: Clock,
    lines: &mut Lines,
) -> io::Result<()> {
    let (app, store) = (apps.open(id), stores.open(id));
    let mut unreadable = app.is_err() || store.is_err();
    let live = match app {
        Ok(Some(files)) => look(&files, id, clock),
        _ => Live::default(),
    };
    let (mut versions, mut seen, mut journal) = (Vec::new(), Seen::All, false);
    let mut its_room = Room::default();
    if let Ok(Some(store)) = store {
        // Anything in the journal's place counts, as for the launch.
        journal = !matches!(store.kind(JOURNAL_JSON), Ok(None));
        match store::versions(&store, id) {
            Ok(found) => (versions, seen) = found,
            Err(_) => unreadable = true,
        }
        its_room = room(&store, &versions, None, &|time| time);
    }
    let mut left_out = live.left_out;
    left_out.unreadable |= unreadable;
    seen.tell(&mut left_out);
    if live.games.is_empty() && versions.is_empty() && !journal && !its_room.full && !left_out.any()
    {
        return Ok(());
    }
    let games = live.games.iter();
    lines.add(App {
        app: id.into(),
        journal,
        games: games
            .map(|g| game_line(g, is_changed(&versions, g)))
            .collect(),
        versions: version_lines(&versions),
        bytes: its_room.bytes,
        stays: its_room.stays,
        full: its_room.full,
        left_out,
    })
}

/// A verb that writes, in the store of the app it names. `app` is the app's folder, for `version` only;
/// the unit does not even show it to the others.
pub fn write<S: Store>(
    request: &Request,
    store: &S,
    app: Option<&S::App>,
    now: &Now,
    out: Out,
) -> io::Result<()> {
    let Some(id) = request.app() else {
        return refuse(Status::BadRequest, out);
    };
    match written(request, id, store, app, now) {
        Ok(Run::Done(written, versions, left_out)) => {
            let room = room(store, &versions, now.known(), now.day);
            print(out, &done(written, &versions, room, left_out))
        }
        Ok(Run::Stopped(status)) => stop(status, id, store, now, out),
        Err(e) => {
            eprintln!("ruya-saves-agent: {id}: {:?}", e.to_string());
            stop(Status::Failed, id, store, now, out)
        }
    }
}

/// How a writing run ended.
enum Run {
    /// With the versions as they are now, and what was not looked at.
    Done(Written, Vec<Stored>, LeftOut),
    /// Before it wrote anything but its sweep.
    Stopped(Status),
}

struct Written {
    status: Status,
    made: Vec<Made>,
    cleared: Vec<String>,
    full_new: bool,
}

impl From<Status> for Written {
    fn from(status: Status) -> Written {
        Written {
            status,
            made: Vec::new(),
            cleared: Vec::new(),
            full_new: false,
        }
    }
}

fn written<S: Store>(
    request: &Request,
    id: &str,
    store: &S,
    app: Option<&S::App>,
    now: &Now,
) -> io::Result<Run> {
    // Until a journal is recovered the app's folder may be half of two states, and the versions it
    // names must stay (RUY-2210 recovers here instead).
    if store.kind(JOURNAL_JSON)?.is_some() {
        return Ok(Run::Stopped(Status::Interrupted));
    }
    store::sweep(store)?;
    let (mut found, seen) = store::versions(store, id)?;
    // Without all of them a number could be given twice, and a version cleared for one that was not read.
    // What the player deletes needs neither, and is the way out.
    let not_whole = match seen {
        Seen::All => None,
        Seen::TooMany => Some(Status::TooMany),
        Seen::Unreadable => Some(Status::Unreadable),
    };
    let deletes = matches!(request, Request::DeleteVersion { .. });
    if let Some(status) = not_whole.filter(|_| !deletes) {
        return Ok(Run::Stopped(status));
    }
    let versions = &mut found;
    if seen == Seen::All {
        date_deletes(store, id, versions, now);
    }
    let mut left_out = LeftOut::default();
    let written = match request {
        Request::List { .. } => Status::BadRequest.into(),
        Request::Version {
            game,
            block,
            reason,
            room,
            app_version,
            commit,
            maker,
            ..
        } => {
            let Some(app) = app else {
                return Ok(Run::Stopped(Status::NotFound));
            };
            let build = Build {
                app_version: app_version.clone(),
                commit: commit.clone(),
                maker: maker.clone(),
            };
            let live = match (game, block) {
                (None, false) => look(app, id, now.clock),
                _ => look_at(app, id, game.as_deref(), now.clock),
            };
            left_out = live.left_out;
            let (mut made, mut new) = (Vec::new(), BTreeSet::new());
            for game in live.games {
                let wanted = Wanted {
                    app: id,
                    reason: (*reason).into(),
                    build: &build,
                    room: *room,
                    made: &new,
                };
                let one = make(store, app, game, versions, &wanted, now);
                // The next one counts it: its number, and the room it takes.
                if let Some(version) = one.version.clone().filter(|_| one.status == Status::Ok) {
                    store::read_again(store, id, versions, &version);
                    new.insert(version);
                }
                made.push(one);
            }
            let full_new = *reason != Asked::Kept && remember_full(store, id, &made);
            let status = match made.is_empty() {
                true => Status::Empty,
                false => Status::Ok,
            };
            // A disk that cannot be measured may be low.
            let room = matches!(is_low(store), Ok(false)).then_some(*room);
            Written {
                status,
                made,
                cleared: clear(store, id, versions, now, room, &new),
                full_new,
            }
        }
        Request::SetKept { version, kept, .. } => {
            let marked = match kept {
                true => keep(store, id, versions, version),
                false => mark(store, id, version, false),
            };
            store::read_again(store, id, versions, version);
            marked.err().unwrap_or(Status::Ok).into()
        }
        Request::DeleteVersion { version, .. } => {
            if !store::is_there(store, version)? {
                return Ok(Run::Stopped(Status::NotFound));
            }
            store::remove(store, version)?;
            versions.retain(|v| v.id != *version);
            Status::Ok.into()
        }
        Request::Trim { room, .. } => {
            let (status, room) = match is_low(store)? {
                true => (Status::NoSpace, None),
                false => (Status::Ok, Some(*room)),
            };
            Written {
                cleared: clear(store, id, versions, now, room, &BTreeSet::new()),
                ..status.into()
            }
        }
    };
    seen.tell(&mut left_out);
    Ok(Run::Done(written, found, left_out))
}

/// The first run whose clock is right gives every delete of an unknown time the present, so that its 30
/// days start now. One that cannot be written (a full disk) stays undated, so it is not cleared for its age,
/// and the next run tries again: the player must be able to make room meanwhile.
fn date_deletes<S: Store>(store: &S, app: &str, versions: &mut Vec<Stored>, now: &Now) {
    let Some(present) = now.known() else {
        return;
    };
    let entries: Vec<_> = versions.iter().filter_map(Stored::entry).collect();
    for id in retention::undated(&entries, present) {
        let dated = store::mark(store, app, &id, |m| m.time = Some(present));
        if let Err(NotMarked::Io(e)) = dated {
            eprintln!("ruya-saves-agent: {app}: {id}: {:?}", e.to_string());
        }
        store::read_again(store, app, versions, &id);
    }
}

/// Keeps in the store whether an automatic run was refused for the app's room; `true` when that is new, so that
/// the player is told once. Only a run that made a version, and refused none for the room or the disk, shows
/// that there is room again.
fn remember_full<S: Store>(store: &S, app: &str, made: &[Made]) -> bool {
    let any = |status| made.iter().any(|one| one.status == status);
    let was = store::is_full(store);
    let kept = match (any(Status::SavesFull), was) {
        (true, false) => store.write(FULL, b""),
        (false, true) if any(Status::Ok) && !any(Status::NoSpace) => store.remove(FULL),
        _ => return false,
    };
    if let Err(e) = kept {
        eprintln!("ruya-saves-agent: {app}: {FULL}: {:?}", e.to_string());
        return false;
    }
    !was
}

/// Clears what §3.3 says of the app's `versions`, which lose it: the deletes whose days are over, what is above
/// the count, and what is above `room`; without one (a low disk) the deletes alone. None of those the run
/// `made`. A version that cannot be removed stays and is counted no more, so that others
/// make the room.
fn clear<S: Store>(
    store: &S,
    app: &str,
    versions: &mut Vec<Stored>,
    now: &Now,
    room: Option<u64>,
    made: &BTreeSet<String>,
) -> Vec<String> {
    let mut cleared = Vec::new();
    let mut stuck: BTreeSet<String> = BTreeSet::new();
    loop {
        let mut entries: Vec<_> = versions.iter().filter_map(Stored::entry).collect();
        for entry in &mut entries {
            entry.kept |= stuck.contains(&entry.id);
        }
        let unread = store::unread(versions);
        let plan = retention::plan(&entries, unread, now.known(), now.day, made);
        let gone = plan.clear(room);
        let known = stuck.len();
        for id in gone {
            if let Err(e) = store::remove(store, &id) {
                eprintln!("ruya-saves-agent: {app}: {id}: {:?}", e.to_string());
            }
            if store::is_gone(store, &id) {
                versions.retain(|v| v.id != id);
                cleared.push(id);
            } else {
                stuck.insert(id);
            }
        }
        if stuck.len() == known {
            return cleared;
        }
    }
}
