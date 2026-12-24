//! The verbs (08 §3.1 to §3.3): `list` over every app of the profile, and the ones that write to the
//! store of one app.

use std::collections::BTreeSet;
use std::io;

use serde::Serialize;

use ruya_flatpak::valid_session_app_id;
use ruya_saves_format::files::Files;
use ruya_saves_format::manifest::Build;

use crate::answer::{App, Done, End, GameLine, Made, Status, Version};
use crate::live::{look, look_at, Clock, LeftOut, Live};
use crate::request::Request;
use crate::retention;
use crate::store::{self, NotMarked, Seen, Store, Stored, JOURNAL_JSON};
use crate::version::{is_changed, keep, make, mark, over, Now, Wanted};

/// The folder that holds one folder for each app: `~/.var/app`, or all the stores.
pub trait Apps {
    type Folder: Files;

    /// The names in it, and whether that is all of them; none when the folder is not there.
    fn names(&self) -> io::Result<(Vec<String>, bool)>;
    /// The folder of `app`; `None` when it has none. A link in its place is an error.
    fn open(&self, app: &str) -> io::Result<Option<Self::Folder>>;
}

/// Where the lines of an answer go.
pub type Out<'a> = &'a mut dyn FnMut(&str) -> io::Result<()>;

fn print(out: Out, line: &impl Serialize) -> io::Result<()> {
    out(&serde_json::to_string(line)?)
}

/// Answers with a status alone: there is no store to look at.
pub fn refuse(status: Status, out: Out) -> io::Result<()> {
    let written = Written::from(status);
    print(out, &done(written, &[], LeftOut::default()))
}

/// Answers with a status and the versions that are in the store.
pub fn stop<S: Store>(status: Status, id: &str, store: &S, out: Out) -> io::Result<()> {
    let mut left_out = LeftOut::default();
    let versions = match store::versions(store, id) {
        Ok((versions, seen)) => {
            left_out.of_store(seen);
            versions
        }
        Err(_) => {
            left_out.unreadable = true;
            Vec::new()
        }
    };
    print(out, &done(status.into(), &versions, left_out))
}

fn done(written: Written, versions: &[Stored], left_out: LeftOut) -> Done<'_> {
    Done {
        status: written.status,
        made: written.made,
        cleared: written.cleared,
        versions: Version::all(versions),
        left_out,
    }
}

/// `list`: one line for each app that has saves, versions or a journal, then the end. One app at a time
/// is looked at and printed, each under its own limits, so none takes the place of another.
pub fn list(apps: &impl Apps, stores: &impl Apps, clock: Clock, out: Out) -> io::Result<()> {
    let mut left_out = false;
    let mut ids = Vec::new();
    for names in [apps.names(), stores.names()] {
        match names {
            Ok((names, all)) => {
                left_out |= !all;
                ids.extend(names.into_iter().filter(|id| valid_session_app_id(id)));
            }
            Err(e) => {
                eprintln!("ruya-saves-agent: list: {:?}", e.to_string());
                left_out = true;
            }
        }
    }
    ids.sort();
    ids.dedup();
    let mut printed = 0;
    for id in &ids {
        printed += usize::from(list_app(id, apps, stores, clock, out)?);
    }
    let end = End {
        end: true,
        apps: printed,
        left_out,
    };
    print(out, &end)
}

/// Prints the line of one app; `false` when it has nothing to tell.
fn list_app(
    id: &str,
    apps: &impl Apps,
    stores: &impl Apps,
    clock: Clock,
    out: Out,
) -> io::Result<bool> {
    let (app, store) = (apps.open(id), stores.open(id));
    let mut unreadable = app.is_err() || store.is_err();
    let live = match app {
        Ok(Some(files)) => look(&files, id, clock),
        _ => Live::default(),
    };
    let (mut versions, mut seen, mut journal) = (Vec::new(), Seen::All, false);
    if let Ok(Some(store)) = store {
        // Anything in the journal's place counts, as for the launch.
        journal = !matches!(store.kind(JOURNAL_JSON), Ok(None));
        match store::versions(&store, id) {
            Ok(found) => (versions, seen) = found,
            Err(_) => unreadable = true,
        }
    }
    let mut left_out = live.left_out;
    left_out.unreadable |= unreadable;
    left_out.of_store(seen);
    if live.games.is_empty() && versions.is_empty() && !journal && !left_out.any() {
        return Ok(false);
    }
    let games = live.games.iter();
    let line = App {
        app: id,
        journal,
        games: games
            .map(|g| GameLine::new(g, is_changed(&versions, g)))
            .collect(),
        versions: Version::all(&versions),
        left_out,
    };
    print(out, &line)?;
    Ok(true)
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
            print(out, &done(written, &versions, left_out))
        }
        Ok(Run::Stopped(status)) => stop(status, id, store, out),
        Err(e) => {
            eprintln!("ruya-saves-agent: {id}: {:?}", e.to_string());
            stop(Status::Failed, id, store, out)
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
}

impl From<Status> for Written {
    fn from(status: Status) -> Written {
        Written {
            status,
            made: Vec::new(),
            cleared: Vec::new(),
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
        Request::List {} => Status::BadRequest.into(),
        Request::Version {
            game,
            block,
            reason,
            others,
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
            let wanted = Wanted {
                app: id,
                reason: (*reason).into(),
                build: &build,
                others: *others,
            };
            let live = match (game, block) {
                (None, false) => look(app, id, now.clock),
                _ => look_at(app, id, game.as_deref(), now.clock),
            };
            left_out = live.left_out;
            let mut made = Vec::new();
            for game in live.games {
                let one = make(store, app, game, versions, &wanted, now);
                // The next one counts it: its number, and the room it takes.
                if let Some(version) = one.version.as_deref().filter(|_| one.status == Status::Ok) {
                    store::read_again(store, id, versions, version);
                }
                made.push(one);
            }
            let status = match made.is_empty() {
                true => Status::Empty,
                false => Status::Ok,
            };
            Written {
                status,
                made,
                cleared: clear(store, id, versions, now, None)?,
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
        Request::Trim { others, .. } => Written {
            cleared: clear(store, id, versions, now, Some(*others))?,
            ..Status::Ok.into()
        },
    };
    left_out.of_store(seen);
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

/// The count of §3.3 over the app's `versions`, which lose what it clears. With the bytes of the other
/// apps' versions (`trim`) also the room that is missing. A version that cannot be removed stays and is
/// counted no more, so that others make the room.
fn clear<S: Store>(
    store: &S,
    app: &str,
    versions: &mut Vec<Stored>,
    now: &Now,
    others: Option<u64>,
) -> io::Result<Vec<String>> {
    let mut cleared = Vec::new();
    let mut stuck: BTreeSet<String> = BTreeSet::new();
    loop {
        let mut entries: Vec<_> = versions.iter().filter_map(Stored::entry).collect();
        for entry in &mut entries {
            entry.kept |= stuck.contains(&entry.id);
        }
        let need = match others {
            None => 0,
            Some(others) => {
                let bytes = entries.iter().map(|e| e.bytes);
                over(store, bytes.fold(0, u64::saturating_add), others)?
            }
        };
        let gone = retention::clear(&entries, now.known(), now.day, need);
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
            return Ok(cleared);
        }
    }
}
