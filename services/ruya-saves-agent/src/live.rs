//! What an app has now (08 §2.1, §3.1): its games, each with its slots, or, when it has no slot at all,
//! one block of everything below `data` and `config`. Names, sizes, times and `slot.json` files only:
//! no save is opened here.

use std::collections::BTreeSet;
use std::sync::atomic::AtomicBool;
use std::time::Duration;

use ruya_fs::walk::{join, walk_every_name, Limits, Meta};
use ruya_fs::{Kind, NotFollowed};
use ruya_play_format::runner::{prefix_rel, PROTON_REL};
use ruya_play_format::state;
use ruya_saves_format::files::{is_no_file, Files};
use ruya_saves_format::limits::{
    MAX_DEPTH, MAX_FILES, MAX_GAMES, MAX_SLOTS, MAX_VERSION, MAX_WITH_STATES,
};
use ruya_saves_format::manifest::{Root, SlotName};
use ruya_saves_format::names::{valid_game, valid_path, valid_slot};
use ruya_saves_format::slot::{self, Fault, Slot, SlotKind, SLOT_JSON};

use crate::store::Seen;

/// A walk of one app's block ends after this, whatever it has seen.
const WALK_TIME: Duration = Duration::from_secs(10);

/// The clock of the walk: the time since some fixed start.
pub type Clock<'a> = &'a dyn Fn() -> Duration;

/// One file a version of the game would take.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Source {
    pub root: Root,
    /// Below the root.
    pub path: String,
    pub size: u64,
    pub modified: i64,
    pub changed: i64,
    pub ino: u64,
}

impl Source {
    fn new(root: Root, path: String, meta: &Meta) -> Source {
        Source {
            root,
            path,
            size: meta.size,
            modified: meta.modified,
            changed: meta.changed,
            ino: meta.ino,
        }
    }

    /// The source at `path` below the app's folder.
    pub fn at_path(path: &str, meta: &Meta) -> Option<Source> {
        let (folder, below) = path.split_once('/')?;
        let root = Root::ALL.into_iter().find(|r| r.folder() == folder)?;
        Some(Source::new(root, below.to_owned(), meta))
    }

    /// Below the app's folder, and below a version's.
    pub fn at(&self) -> String {
        join(self.root.folder(), &self.path)
    }
}

/// One slot folder with a `slot.json`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LiveSlot {
    pub kind: SlotKind,
    pub slot: String,
    /// `Missing` is never here: such a folder is no slot.
    pub state: Result<Slot, Fault>,
    /// Whether the last write has its picture.
    pub picture: bool,
}

impl LiveSlot {
    pub fn name(&self) -> SlotName {
        SlotName {
            kind: self.kind,
            slot: self.slot.clone(),
        }
    }
}

/// One game, or the app's block.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Game {
    /// `None`: the block.
    pub game: Option<String>,
    pub slots: Vec<LiveSlot>,
    /// What a version takes, in order.
    pub sources: Vec<Source>,
    /// The size of everything, the states a version leaves out included.
    pub bytes: u64,
    /// Saves and states together are too big: a version takes the saves.
    pub states_left_out: bool,
    /// Too big for a version, or it has more files than are looked at, or a block that cannot be read
    /// whole.
    pub too_large: bool,
    /// A folder of the game cannot be read, so slots may be there that nobody saw.
    pub unreadable: bool,
    /// Its slots beyond the app's limit, which were not looked at.
    pub more_slots: Vec<SlotName>,
    /// Something went away while it was looked at: this is no moment of it.
    pub moving: bool,
}

/// What was not looked at, or not told, because the app is over a limit.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, serde::Serialize)]
pub struct LeftOut {
    pub games: bool,
    pub slots: bool,
    pub files: bool,
    pub versions: bool,
    /// A folder that cannot be read, or is a link.
    pub unreadable: bool,
}

impl LeftOut {
    /// What of the store's versions was `seen`.
    pub fn of_store(&mut self, seen: Seen) {
        self.versions = seen != Seen::All;
        self.unreadable |= seen == Seen::Unreadable;
    }

    pub fn any(&self) -> bool {
        self.games || self.slots || self.files || self.versions || self.unreadable
    }
}

/// An app's games, by name.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Live {
    pub games: Vec<Game>,
    pub left_out: LeftOut,
}

/// The folder of a slot below the app's folder and below a version's.
pub fn slot_folder(kind: SlotKind, game: &str, slot: &str) -> String {
    format!("{}/{}", Root::Data.folder(), slot_path(kind, game, slot))
}

fn slot_path(kind: SlotKind, game: &str, slot: &str) -> String {
    format!("{}/{game}/{slot}", kind.folder())
}

/// Everything the app `app` has below its folder `files`.
pub fn look<F: Files>(files: &F, app: &str, clock: Clock) -> Live {
    let mut look = Look::new(files);
    let mut names = BTreeSet::new();
    for kind in SlotKind::ALL {
        let folder = join(Root::Data.folder(), kind.folder());
        names.extend(look.folders(&folder, valid_game).names);
    }
    let mut games = Vec::new();
    for name in names {
        let first = look.slots == MAX_SLOTS;
        let game = look.game(&name);
        // The rest of the app's limits was not enough for this game: it is left out, never told by half.
        // Only one that is over them alone has its first slots.
        if !first && (look.left_out.files || look.left_out.slots) {
            break;
        }
        // A folder without a slot is no game: an app at level 0 may use `saves` as it likes.
        let Some(game) = game else {
            continue;
        };
        if games.len() == MAX_GAMES {
            look.left_out.games = true;
            break;
        }
        games.push(game);
    }
    if games.iter().all(|game| game.slots.is_empty()) {
        // No slot was seen. A folder that cannot be read is a part of the block that cannot.
        games = look.block(app, clock).into_iter().collect();
    }
    Live {
        games,
        left_out: look.left_out,
    }
}

/// One game alone, or the block (`None`); no game when nothing is there.
pub fn look_at<F: Files>(files: &F, app: &str, game: Option<&str>, clock: Clock) -> Live {
    let mut look = Look::new(files);
    let found = match game {
        Some(name) => look.game(name),
        None => look.block(app, clock),
    };
    Live {
        games: found.into_iter().collect(),
        left_out: look.left_out,
    }
}

/// The names in a folder, sorted.
#[derive(Default)]
struct Names {
    names: Vec<String>,
    /// There are more than may be looked at.
    truncated: bool,
    /// The folder or an entry of it could not be read, or the folder is a link.
    unreadable: bool,
    /// Something is there that is no slot and no game, whatever it is, but would be a part of a block that
    /// a version cannot hold: a name that is not UTF-8, or a file in the place of the folder.
    odd: bool,
}

impl Names {
    fn all(&self) -> bool {
        !self.truncated && !self.unreadable && !self.odd
    }
}

struct Look<'a, F> {
    files: &'a F,
    /// How many more entries and slots may be looked at.
    entries: usize,
    slots: usize,
    left_out: LeftOut,
}

impl<'a, F: Files> Look<'a, F> {
    fn new(files: &'a F) -> Self {
        Look {
            files,
            entries: MAX_FILES,
            slots: MAX_SLOTS,
            left_out: LeftOut::default(),
        }
    }

    /// The names in `folder`; none when it is not there. A link is not followed.
    fn names(&mut self, folder: &str) -> Names {
        let no_folder = Names {
            odd: true,
            ..Names::default()
        };
        let listed = match self.files.kind(folder) {
            Ok(None) => return Names::default(),
            Ok(Some(Kind::Dir)) => self.files.list(folder, self.entries, &|| false).ok(),
            Ok(Some(Kind::File | Kind::Other)) => return no_folder,
            // A folder above it is none.
            Err(e) if is_no_file(&e) && !NotFollowed::is(&e) => return no_folder,
            Ok(Some(Kind::Link)) | Err(_) => None,
        };
        let Some(mut listing) = listed else {
            if self.is_gone(folder) {
                return Names::default();
            }
            self.left_out.unreadable = true;
            return Names {
                unreadable: true,
                ..Names::default()
            };
        };
        self.left_out.files |= listing.truncated;
        let seen = listing.names.len() + listing.skipped + listing.failed;
        self.entries = self.entries.saturating_sub(seen);
        self.left_out.unreadable |= listing.failed > 0;
        listing.names.sort();
        Names {
            names: listing.names,
            truncated: listing.truncated,
            unreadable: listing.failed > 0,
            odd: listing.skipped > 0,
        }
    }

    fn is_gone(&self, path: &str) -> bool {
        matches!(self.files.kind(path), Ok(None))
    }

    /// The names in `folder` that `valid` takes and that are folders themselves.
    fn folders(&mut self, folder: &str, valid: impl Fn(&str) -> bool) -> Names {
        let mut found = self.names(folder);
        found.names.retain(|name| {
            valid(name)
                && match self.files.kind(&join(folder, name)) {
                    Ok(kind) => kind == Some(Kind::Dir),
                    Err(_) => {
                        found.unreadable = true;
                        false
                    }
                }
        });
        self.left_out.unreadable |= found.unreadable;
        found
    }

    fn game(&mut self, name: &str) -> Option<Game> {
        let mut game = Game {
            game: Some(name.to_owned()),
            ..Game::default()
        };
        let mut states = Vec::new();
        for kind in SlotKind::ALL {
            let folder = join(&join(Root::Data.folder(), kind.folder()), name);
            let slots = self.folders(&folder, valid_slot);
            game.unreadable |= slots.unreadable;
            game.too_large |= slots.truncated;
            for slot in slots.names {
                let at = slot_folder(kind, name, &slot);
                if self.slots == 0 {
                    let json = self.files.kind(&join(&at, SLOT_JSON));
                    if !matches!(json, Ok(None)) {
                        self.left_out.slots = true;
                        game.more_slots.push(SlotName { kind, slot });
                    }
                    continue;
                }
                let state = slot::read(self.files, &at, kind);
                if state == Err(Fault::Missing) {
                    continue;
                }
                self.slots -= 1;
                let picture = state
                    .as_ref()
                    .ok()
                    .and_then(|s| s.current.picture_in(self.files, &at));
                if let Ok(found) = &state {
                    let path = slot_path(kind, name, &slot);
                    let source = |file: &str| self.source(join(&path, file));
                    // Data of another size is damaged and may be of any size: a version looks at the
                    // write before it then.
                    let data = source(&found.current.data_name());
                    let data = data.filter(|s| s.size == found.current.size);
                    let taken = [source(SLOT_JSON), data, picture.as_deref().and_then(source)];
                    match kind {
                        SlotKind::Save => game.sources.extend(taken.into_iter().flatten()),
                        SlotKind::State => states.extend(taken.into_iter().flatten()),
                    }
                }
                game.slots.push(LiveSlot {
                    kind,
                    slot,
                    state,
                    picture: picture.is_some(),
                });
            }
        }
        if game.slots.is_empty() && !game.unreadable && !game.too_large {
            return None;
        }
        game.bytes = bytes(&game.sources).saturating_add(bytes(&states));
        if game.bytes <= MAX_WITH_STATES {
            game.sources.append(&mut states);
        }
        game.states_left_out = !states.is_empty();
        let nothing_left = game.states_left_out && game.sources.is_empty();
        game.too_large |= nothing_left || bytes(&game.sources) > MAX_VERSION;
        game.sources.sort();
        Some(game)
    }

    /// The regular file `path` below `data`.
    fn source(&self, path: String) -> Option<Source> {
        let meta = self.files.stat(&join(Root::Data.folder(), &path)).ok()?;
        (meta.kind == Kind::File).then(|| Source::new(Root::Data, path, &meta))
    }

    fn block(&mut self, app: &str, clock: Clock) -> Option<Game> {
        let mut game = Game::default();
        let mut whole = true;
        let started = clock();
        for root in Root::ALL {
            let found = self.names(root.folder());
            whole &= found.all();
            for name in found.names {
                if root == Root::Data && is_left_out(app, &name) {
                    continue;
                }
                let at = join(root.folder(), &name);
                match self.files.stat(&at) {
                    Ok(meta) if meta.kind == Kind::File => {
                        game.sources.push(Source::new(root, name, &meta));
                    }
                    Ok(meta) if meta.kind == Kind::Dir => {
                        let time = WALK_TIME.saturating_sub(clock().saturating_sub(started));
                        whole &= self.walk(root, &name, clock, time, &mut game);
                    }
                    // A link, a FIFO or a socket holds no data.
                    Ok(_) => {}
                    Err(_) if self.is_gone(&at) => game.moving = true,
                    Err(_) => whole = false,
                }
            }
        }
        self.left_out.files |= !whole;
        // Empty folders and links alone: the app has no data yet.
        if game.sources.is_empty() && whole && !game.moving {
            return None;
        }
        game.sources.sort();
        game.bytes = bytes(&game.sources);
        game.too_large = !whole || game.bytes > MAX_VERSION;
        Some(game)
    }

    /// The files below the folder `name`, for at most `time`; whether that was all of them.
    fn walk(
        &mut self,
        root: Root,
        name: &str,
        clock: Clock,
        time: Duration,
        game: &mut Game,
    ) -> bool {
        let limits = Limits {
            depth: MAX_DEPTH - 1,
            entries: self.entries,
            time,
        };
        let at = join(root.folder(), name);
        let (mut seen, mut named) = (0, true);
        let walked = walk_every_name(
            self.files,
            clock,
            &at,
            &limits,
            &AtomicBool::new(false),
            &mut |rel, meta| {
                seen += 1;
                if meta.kind == Kind::File {
                    let path = join(name, &rel.join("/"));
                    named &= valid_path(&path);
                    game.sources.push(Source::new(root, path, meta));
                }
            },
        );
        self.entries = self.entries.saturating_sub(seen);
        let failed = match walked {
            Ok(outcome) if !outcome.partial => return named,
            Ok(outcome) => {
                let folder = outcome.unreadable.map(|u| join(&at, &u.rel.join("/")));
                outcome.unstated.or(folder)
            }
            Err(_) => Some(at),
        };
        match failed {
            Some(path) if self.is_gone(&path) => {
                game.moving = true;
                named
            }
            _ => false,
        }
    }
}

fn bytes(sources: &[Source]) -> u64 {
    let sizes = sources.iter().map(|s| s.size);
    sizes.fold(0, u64::saturating_add)
}

/// What a block never holds of a `.play` package's `data` (08 §3.1, until RUY-138): the Windows prefix,
/// which is no save and has tens of thousands of files, and the launcher's record of that prefix.
fn is_left_out(app: &str, name: &str) -> bool {
    app.starts_with("play.")
        && (Some(name) == prefix_rel("wine")
            || name == PROTON_REL.compat_data
            || name == state::DIR)
}
