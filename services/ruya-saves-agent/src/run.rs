//! The verbs (08 §3.1 to §3.3): `list` over every app of the profile, and the ones that write to the
//! store of one app.

use std::io;

use serde::Serialize;

use ruya_flatpak::valid_session_app_id;
use ruya_saves_format::files::Files;
use ruya_saves_format::manifest::Build;

use crate::answer::{App, Done, End, GameLine, Made, Status, Version};
use crate::live::{look, look_at, Clock, Live};
use crate::request::Request;
use crate::retention;
use crate::store::{self, Store, Stored, JOURNAL_JSON};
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

/// Answers with a status alone.
pub fn refuse(status: Status, out: Out) -> io::Result<()> {
    print(out, &done(status, &[]))
}

fn done(status: Status, versions: &[Stored]) -> Done<'_> {
    Done {
        status,
        made: Vec::new(),
        cleared: Vec::new(),
        versions: Version::all(versions),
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
    let (mut versions, mut all, mut journal) = (Vec::new(), true, false);
    if let Ok(Some(store)) = store {
        // Anything in the journal's place counts, as for the launch.
        journal = !matches!(store.kind(JOURNAL_JSON), Ok(None));
        match store::versions(&store, id) {
            Ok(found) => (versions, all) = found,
            Err(_) => unreadable = true,
        }
    }
    let mut left_out = live.left_out;
    left_out.unreadable |= unreadable;
    left_out.versions = !all;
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
    let mut versions = Vec::new();
    match written(request, id, store, app, &mut versions, now) {
        Ok(written) => {
            let done = Done {
                made: written.made,
                cleared: written.cleared,
                ..done(written.status, &versions)
            };
            print(out, &done)
        }
        Err(e) => {
            eprintln!("ruya-saves-agent: {id}: {:?}", e.to_string());
            refuse(Status::Failed, out)
        }
    }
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
    versions: &mut Vec<Stored>,
    now: &Now,
) -> io::Result<Written> {
    // Until a journal is recovered the app's folder may be half of two states, and the versions it
    // names must stay (RUY-2210 recovers here instead).
    if store.kind(JOURNAL_JSON)?.is_some() {
        return Ok(Status::Interrupted.into());
    }
    store::sweep(store)?;
    (*versions, _) = store::versions(store, id)?;
    match request {
        Request::List {} => Ok(Status::BadRequest.into()),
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
                return Ok(Status::NotFound.into());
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
            let games = match (game, block) {
                (None, false) => look(app, id, now.clock).games,
                _ => look_at(app, id, game.as_deref(), now.clock)
                    .into_iter()
                    .collect(),
            };
            let mut made = Vec::new();
            for game in games {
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
            Ok(Written {
                status,
                made,
                cleared: clear(store, versions, now, None)?,
            })
        }
        Request::SetKept { version, kept, .. } => {
            let marked = match kept {
                true => keep(store, id, versions, version),
                false => mark(store, id, version, false),
            };
            store::read_again(store, id, versions, version);
            Ok(marked.err().unwrap_or(Status::Ok).into())
        }
        Request::DeleteVersion { version, .. } => {
            if !versions.iter().any(|v| v.id == *version) {
                return Ok(Status::NotFound.into());
            }
            store::remove(store, version)?;
            versions.retain(|v| v.id != *version);
            Ok(Status::Ok.into())
        }
        Request::Trim { others, .. } => Ok(Written {
            cleared: clear(store, versions, now, Some(*others))?,
            ..Status::Ok.into()
        }),
    }
}

/// The count of §3.3 over the app's `versions`, which lose what it clears. With the bytes of the other apps' versions (`trim`) also the room that is missing.
fn clear<S: Store>(
    store: &S,
    versions: &mut Vec<Stored>,
    now: &Now,
    others: Option<u64>,
) -> io::Result<Vec<String>> {
    let entries: Vec<_> = versions.iter().filter_map(Stored::entry).collect();
    let need = match others {
        None => 0,
        Some(others) => {
            let own = entries
                .iter()
                .fold(0u64, |sum, e| sum.saturating_add(e.bytes));
            over(store, own, others)?
        }
    };
    let gone = retention::clear(&entries, now.time, now.day, need);
    for id in &gone {
        store::remove(store, id)?;
    }
    versions.retain(|v| !gone.contains(&v.id));
    Ok(gone)
}
