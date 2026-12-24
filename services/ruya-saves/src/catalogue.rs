//! The saves of the signed-in profile as the last answers of the agent told them, and what the bus asks of them:
//! games with one opaque id each, their slots and versions, what each app's versions take. Pure; what
//! is put in was checked by `ruya_saves_format::answer`.

use std::collections::BTreeMap;

use ruya_play_format::sha256_hex;
use ruya_saves_format::answer::{App, Done, GameLine, List, Status, Version};
use ruya_saves_format::limits::DELETED_SECS;
use ruya_saves_format::manifest::{known_times, Reason};
use ruya_saves_format::slot::SlotKind;

use crate::room::{room_of, Use};

/// A game of an app: its folder's name, or `None` for the app's block.
pub type Name = Option<String>;

/// Hex digits of an id.
const ID: usize = 32;

/// The id of a game or version on the bus: the same for as long as it is there, and nothing can be read from it.
fn id(what: &str, app: &str, name: &str) -> String {
    let mut hash = sha256_hex(format!("{what}\0{app}\0{name}").as_bytes());
    hash.truncate(ID);
    hash
}

pub fn game_id(app: &str, game: Option<&str>) -> String {
    match game {
        Some(game) => id("game", app, game),
        None => id("block", app, ""),
    }
}

pub fn version_id(app: &str, version: &str) -> String {
    id("version", app, version)
}

/// What `ListGames` says of a game, but for what the running apps and Library1 say.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Game {
    pub id: String,
    pub app: String,
    pub name: Name,
    pub title: Option<String>,
    pub system: Option<String>,
    pub saves: u32,
    pub states: u32,
    pub bytes: u64,
    pub changed: i64,
    pub versions: u32,
    pub versions_bytes: u64,
    pub deleted: bool,
    pub deleted_until: Option<i64>,
    pub too_large: bool,
    pub unreadable: bool,
    pub states_left_out: bool,
}

/// The parts of one game: what it has now, and its versions, newest first.
#[derive(Default, PartialEq)]
struct Parts<'a> {
    line: Option<&'a GameLine<'static>>,
    versions: Vec<&'a Version<'static>>,
}

/// The parts of an app by game. A damaged version names no game: it is in none.
fn parts<'a>(app: &'a App<'static>) -> BTreeMap<Option<&'a str>, Parts<'a>> {
    let mut games: BTreeMap<_, Parts> = BTreeMap::new();
    for line in &app.games {
        games.entry(line.game.as_deref()).or_default().line = Some(line);
    }
    for version in app.versions.iter().filter(|v| !v.damaged) {
        let game = games.entry(version.game.as_deref()).or_default();
        game.versions.push(version);
    }
    games
}

fn view(app: &str, name: Option<&str>, parts: &Parts) -> Game {
    let line = parts.line;
    let newest = parts.versions.first().copied();
    let count = |kind| {
        let slots = line.map_or(&[][..], |l| &l.slots);
        slots.iter().filter(|s| s.kind == kind).count() as u32
    };
    // What the game says of itself now goes before what it said then.
    let titles = (line.and_then(|l| l.title.as_deref())).into_iter();
    let title = titles.chain(parts.versions.iter().filter_map(|v| v.title.as_deref()));
    let systems = (line.and_then(|l| l.system.as_deref())).into_iter();
    let system = systems.chain(parts.versions.iter().filter_map(|v| v.system.as_deref()));
    let deleted = line.is_none() && newest.is_some_and(is_deleted);
    let time = newest.and_then(|v| v.time);
    let sizes = parts.versions.iter().map(|v| v.bytes);
    Game {
        id: game_id(app, name),
        app: app.to_owned(),
        name: name.map(str::to_owned),
        title: { title }.next().map(str::to_owned),
        system: { system }.next().map(str::to_owned),
        saves: count(SlotKind::Save),
        states: count(SlotKind::State),
        bytes: line.map_or(0, |l| l.bytes),
        changed: line.map_or(time.unwrap_or(0), |l| l.changed_at),
        versions: parts.versions.len() as u32,
        versions_bytes: sizes.fold(0, u64::saturating_add),
        deleted,
        deleted_until: time
            .filter(|_| deleted)
            .map(|t| t.saturating_add(DELETED_SECS)),
        too_large: line.is_some_and(|l| l.too_large),
        unreadable: line.is_some_and(|l| l.unreadable),
        states_left_out: line.is_some_and(|l| l.states_left_out),
    }
}

fn is_deleted(version: &Version) -> bool {
    version.reason == Some(Reason::Deleted)
}

/// One app, and what of it is asked often.
#[derive(Debug)]
struct Entry {
    line: App<'static>,
    games: Vec<Game>,
}

impl Entry {
    fn new(line: App<'static>) -> Entry {
        let parts = parts(&line);
        let games = parts.iter().map(|(name, p)| view(&line.app, *name, p));
        let games = games.collect();
        Entry { line, games }
    }

    fn is_empty(&self) -> bool {
        let line = &self.line;
        let nothing = line.games.is_empty() && line.versions.is_empty();
        nothing && !line.journal && !line.full && !line.left_out.any()
    }
}

/// The ids of the games of which `old` and `new`, the same app before and after, say something else.
fn differing(old: Option<&App<'static>>, new: Option<&App<'static>>) -> Vec<String> {
    let Some(app) = old.or(new).map(|a| a.app.as_ref()) else {
        return Vec::new();
    };
    let (old, new) = (
        old.map(parts).unwrap_or_default(),
        new.map(parts).unwrap_or_default(),
    );
    let gone = old.keys().filter(|name| !new.contains_key(*name));
    let changed = new.iter().filter(|(name, p)| old.get(*name) != Some(p));
    let names = gone.chain(changed.map(|(name, _)| name));
    names.map(|name| game_id(app, *name)).collect()
}

/// What an app says beside its games.
fn beside<'a>(app: &'a App<'static>) -> impl PartialEq + 'a {
    let damaged = app.versions.iter().filter(|v| v.damaged);
    let damaged: Vec<_> = damaged.map(|v| &v.version).collect();
    (damaged, app.bytes, app.stays, app.journal, app.left_out)
}

/// What changed in the catalogue.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Changes {
    /// The ids of the games that are another now, new or gone.
    pub games: Vec<String>,
    /// Something of an app beside its games, or of the profile.
    pub more: bool,
}

impl Changes {
    fn between(old: Option<&App<'static>>, new: Option<&App<'static>>) -> Changes {
        Changes {
            games: differing(old, new),
            more: old.map(beside) != new.map(beside),
        }
    }

    pub fn add(&mut self, other: Changes) {
        self.games.extend(other.games);
        self.more |= other.more;
    }

    pub fn any(&self) -> bool {
        self.more || !self.games.is_empty()
    }
}

/// Where a version is: its app and its name there.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Place {
    pub app: String,
    pub name: String,
    pub game: Option<Game>,
}

#[derive(Debug, Default)]
pub struct Catalogue {
    apps: BTreeMap<String, Entry>,
    /// What all versions may take, as far as the disk could be measured.
    pub limit: Option<u64>,
    /// There are more apps than were looked at.
    pub left_out: bool,
}

impl Catalogue {
    /// Takes over a whole list.
    pub fn take_list(&mut self, list: List) -> Changes {
        let mut changes = Changes {
            more: (self.limit, self.left_out) != (list.end.limit, list.end.left_out),
            ..Changes::default()
        };
        (self.limit, self.left_out) = (list.end.limit, list.end.left_out);
        let mut old = std::mem::take(&mut self.apps);
        for line in list.apps {
            let before = old.remove(line.app.as_ref());
            changes.add(Changes::between(
                before.as_ref().map(|e| &e.line),
                Some(&line),
            ));
            self.apps.insert(line.app.to_string(), Entry::new(line));
        }
        for gone in old.values() {
            changes.add(Changes::between(Some(&gone.line), None));
        }
        changes
    }

    /// Takes over the versions of `app` as a writing run left them.
    pub fn take_done(&mut self, app: &str, done: Done<'static>) -> Changes {
        let old = self.apps.remove(app).map(|e| e.line);
        let mut line = old.clone().unwrap_or_else(|| App {
            app: app.to_owned().into(),
            journal: false,
            games: Vec::new(),
            versions: Vec::new(),
            bytes: 0,
            stays: 0,
            full: false,
            left_out: Default::default(),
        });
        // Only a run that was stopped by it knows of a journal; any other found none.
        line.journal = done.status == Status::Interrupted;
        (line.versions, line.full) = (done.versions, done.full);
        (line.bytes, line.stays) = (done.bytes, done.stays);
        line.left_out.versions = done.left_out.versions;
        for made in &done.made {
            let same = matches!(made.status, Status::Ok | Status::Unchanged);
            let of = |g: &&mut GameLine| g.game.as_deref() == made.game.as_deref();
            if let Some(game) = line.games.iter_mut().find(of).filter(|_| same) {
                game.changed = false;
            }
        }
        let entry = Entry::new(line);
        let changes = Changes::between(old.as_ref(), Some(&entry.line));
        if !entry.is_empty() {
            self.apps.insert(app.to_owned(), entry);
        }
        changes
    }

    /// The app's saves are about to go.
    pub fn forget(&mut self, app: &str) -> Changes {
        let old = self.apps.remove(app);
        Changes::between(old.as_ref().map(|e| &e.line), None)
    }

    pub fn app(&self, app: &str) -> Option<&App<'static>> {
        self.apps.get(app).map(|e| &e.line)
    }

    pub fn apps(&self) -> impl Iterator<Item = &App<'static>> {
        self.apps.values().map(|e| &e.line)
    }

    /// Every game, the newest `changed` first.
    pub fn games(&self) -> Vec<&Game> {
        let mut games: Vec<_> = self.apps.values().flat_map(|e| &e.games).collect();
        games.sort_by(|a, b| (b.changed, &a.id).cmp(&(a.changed, &b.id)));
        games
    }

    pub fn games_of(&self, app: &str) -> &[Game] {
        self.apps.get(app).map_or(&[], |e| &e.games)
    }

    pub fn game(&self, id: &str) -> Option<&Game> {
        let mut games = self.apps.values().flat_map(|e| &e.games);
        games.find(|g| g.id == id)
    }

    /// What `game` has now.
    pub fn line(&self, game: &Game) -> Option<&GameLine<'static>> {
        let mut lines = self.app(&game.app)?.games.iter();
        lines.find(|l| l.game.as_deref() == game.name.as_deref())
    }

    /// The versions of `game`, newest first.
    pub fn versions<'a>(&'a self, game: &'a Game) -> impl Iterator<Item = &'a Version<'static>> {
        let versions = self.app(&game.app).map_or(&[][..], |a| &a.versions);
        let name = game.name.as_deref();
        let its = move |v: &&Version| !v.damaged && v.game.as_deref() == name;
        versions.iter().filter(its)
    }

    pub fn version(&self, id: &str) -> Option<Place> {
        let find = |e: &Entry| {
            let app = e.line.app.as_ref();
            let mut versions = e.line.versions.iter();
            let version = versions.find(|v| version_id(app, &v.version) == id)?;
            let its = |g: &&Game| !version.damaged && g.name.as_deref() == version.game.as_deref();
            Some(Place {
                app: app.to_owned(),
                name: version.version.to_string(),
                game: e.games.iter().find(its).cloned(),
            })
        };
        self.apps.values().find_map(find)
    }

    pub fn uses(&self) -> Vec<Use<'_>> {
        let of = |a: &'_ App<'static>| (a.bytes, a.stays);
        let uses = self.apps.iter().map(|(app, e)| {
            let (bytes, stays) = of(&e.line);
            Use { app, bytes, stays }
        });
        uses.collect()
    }

    pub fn bytes(&self) -> u64 {
        (self.apps()).fold(0, |sum, a| sum.saturating_add(a.bytes))
    }

    /// The room of `app`'s versions (08 §3.3); `None` when the limit is not known.
    pub fn room(&self, app: &str) -> Option<u64> {
        self.limit.map(|limit| room_of(limit, &self.uses(), app))
    }

    /// Whether, by the numbers, a version of each game of `app` that `wants` one fits in its room, made for
    /// `reason`. It is a forecast: the agent alone knows, when it has checked its copies.
    pub fn fits(&self, app: &str, reason: Reason, wants: impl Fn(&GameLine) -> bool) -> bool {
        let (Some(line), Some(room)) = (self.app(app), self.room(app)) else {
            return true;
        };
        let mut games = line.games.iter().filter(|g| wants(g));
        games.all(|g| needs(line, g, reason) <= room)
    }

    /// The apps with a deleted save whose 30 days are over at `now`, a time that can be believed, or have not begun
    /// as its time is not known: only a run clears or dates it.
    pub fn overdue(&self, now: i64) -> Vec<String> {
        let due = |a: &&App| {
            let oldest_first = a.versions.iter().rev();
            let known = known_times(oldest_first.clone().map(|v| v.time), now);
            let over = |v: &Version| {
                v.time
                    .is_some_and(|t| now.saturating_sub(t) >= DELETED_SECS)
            };
            let mut each = oldest_first.zip(known);
            can_write(a) && each.any(|(v, known)| is_deleted(v) && (!known || over(v)))
        };
        let apps = self.apps().filter(due);
        apps.map(|a| a.app.to_string()).collect()
    }

    pub fn has_deleted(&self) -> bool {
        self.apps().any(|a| a.versions.iter().any(is_deleted))
    }
}

/// Whether a run would write anything in the store of `app` but what the player deletes.
pub fn can_write(app: &App) -> bool {
    !app.journal && !app.left_out.versions
}

/// Whether a game would get a version when it changed.
pub fn can_be_kept(game: &GameLine) -> bool {
    !game.too_large && !game.unreadable
}

/// What the app's never cleared versions take once there is a new one of `game`, made for `reason`: it takes the
/// place of the newest automatic one, and a `played` one also that of the newest `played` one (08 §3.3).
fn needs(app: &App, game: &GameLine, reason: Reason) -> u64 {
    let automatic = |v: &&Version| {
        let automatic = !v.kept && !is_deleted(v) && v.reason.is_some();
        automatic && v.game == game.game
    };
    let mut newest_first = app.versions.iter().filter(automatic);
    let newest = newest_first.next();
    let played = |v: &&Version| v.reason == Some(Reason::Played);
    let good = newest.filter(played).or_else(|| newest_first.find(played));
    let is_good = |v: &Version| good.is_some_and(|good| good.version == v.version);
    // Without another normal end the last good one stays.
    let ended = reason == Reason::Played;
    let mut replaced = 0u64;
    for (version, gone) in [
        (newest, newest.is_some_and(|v| ended || !is_good(v))),
        (good, ended && !newest.is_some_and(is_good)),
    ] {
        let bytes = version.filter(|_| gone).map_or(0, |v| v.bytes);
        replaced = replaced.saturating_add(bytes);
    }
    let saves = game.slots.iter().filter(|s| s.kind == SlotKind::Save);
    let sizes = saves.filter_map(|s| s.save.as_ref()).map(|s| s.size);
    let size = match game.states_left_out {
        true => sizes.fold(0, u64::saturating_add),
        false => game.bytes,
    };
    app.stays.saturating_sub(replaced).saturating_add(size)
}

#[cfg(test)]
#[path = "catalogue_tests.rs"]
mod tests;
