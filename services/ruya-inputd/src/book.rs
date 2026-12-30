//! Controller profiles per console profile (06-input.md §7, §7.1): the built-in profiles, the stored
//! ones, where each is assigned, and what a pad gets from them. Pure: files go through
//! `ProfileStore` (`DirStore` on the console, `MemStore` in tests and development).
//!
//! Rules:
//! - A console profile's files are read once, by `read`, away from the `Book` (06 §7.1): the caller
//!   asks `begin_read`, reads without holding the book, and hands the result to `end_read`. Until
//!   then its pads have the defaults and the calls about its profiles answer `failed`. One read at a
//!   time per console profile.
//! - A change is made on a `draft` of one console profile's shelf, away from the `Book` too, which
//!   `adopt`s it afterwards. The caller makes the reads and the changes one after the other.
//! - A write is on the disk when it answers (the file, then its directory); removals are once
//!   `sync` says so.
//! - A change that writes assignments does that before the profiles they name, so no failure leaves
//!   an assignment that could come into force later. After a failed write the shelf is read from the
//!   files again (`settle`): a flush can fail with the new file already in place, and memory must
//!   be what a restart reads.
//! - A read is whole or none: a file that is there and cannot be read fails it. A book that knew only
//!   a part would write that part back (an assignment whose profile it does not know goes).
//! - A control file (`ASSIGNMENTS`, `SETTINGS`) that is no such document is set aside, never written
//!   over; the console profile starts without it.
//! - Built-in: `default` (every input to itself, the default stick settings of 06 §7) and
//!   `nintendo` (the Nintendo button layout for games: south <-> east, west <-> north). They cannot
//!   be saved over, deleted or stored.
//! - `inherits` names a layout, a built-in (`invalid` otherwise): where the four face buttons go,
//!   under the profile's own mappings. No stored profile is another's parent.
//! - At most `MAX_PROFILES` stored profiles per console profile, and `MAX_CONTROL_BYTES` of
//!   assignments (`full`).
//! - Every file is validated when it is loaded; a file that fails (or whose name is not its id)
//!   is left on disk, reported in the journal and not used.
//! - Assignments: one per place, a level (all games, or one item: `Level`) and a slot there (all
//!   controllers, a family, one device: `Slot`). Each names a profile whose own scope and `match` say
//!   that place, or, for all games, a built-in. Changing one place never touches another; a save that
//!   moves an assigned profile, and a delete, take it out of its place.
//! - A pad gets one profile per level, that of its device's slot, else its family's, else all
//!   controllers', merged from `default` up: all games, the app, the game. A guest's app and game are
//!   the signed-in profile's (`Whose`).

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use crate::engine::{Engine, Resolved, StickSettings};
use crate::mapping::Confirm;
use crate::place::{Level, Running, Slot, ALL_GAMES};
use crate::profile::{self, Input, Mapping, Profile, Scope, Stick, Target};
use crate::routing::Status;
use ruya_ids::valid_profile_id;

pub const DEFAULT_ID: &str = "default";
pub const NINTENDO_ID: &str = "nintendo";
/// `Summary::layout` of the layout `default`.
const STANDARD: &str = "standard";
/// The most stored profiles of one console profile.
pub const MAX_PROFILES: usize = 256;
/// The file of the assignments; not a profile id (ids start with a letter or digit).
pub const ASSIGNMENTS: &str = "_assignments.json";
/// The file of the console profile's own input settings (the Confirm button, 06 section 11.2);
/// not a profile id either.
pub const SETTINGS: &str = "_settings.json";
/// The most profile files a read takes, those that are refused included: more fail it.
const MAX_PROFILE_FILES: usize = 512;
/// The largest control file that is read, and so written: a larger one fails the read, never a part of
/// it.
const MAX_CONTROL_BYTES: usize = 256 * 1024;
/// How many console profiles `list_consoles` names.
const MAX_CONSOLES: usize = 256;

/// What a console profile's directory holds.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Files {
    /// The text of `ASSIGNMENTS` and of `SETTINGS`; `None` when there is no such file.
    pub assignments: Option<String>,
    pub settings: Option<String>,
    /// The other files: (name, text).
    pub profiles: Vec<(String, String)>,
}

/// The files of the console profiles' directories. Shared: they are read and written away from the
/// `Book`, on the service's profile thread.
pub trait ProfileStore: Send + Sync {
    /// Every regular file. A missing directory has none; a file that cannot be read is an error.
    fn read_all(&self, console: &str) -> io::Result<Files>;
    /// Keeps a garbled file under another name, which it answers.
    fn set_aside(&self, console: &str, name: &str) -> io::Result<String>;
    /// Writes a file whole (a crash leaves the old one or the new one).
    fn write(&self, console: &str, name: &str, text: &str) -> io::Result<()>;
    /// Removes a file; a file that is not there is no error. It stays removed through a power cut
    /// only after `sync`.
    fn remove(&self, console: &str, name: &str) -> io::Result<()>;
    /// Flushes the console profile's directory, once after its removals.
    fn sync(&self, console: &str) -> io::Result<()>;
    /// Removes the console profile's directory and everything in it (RUY-468); a directory that
    /// is not there is no error. On an error, part of it may be left (the next sweep tries again).
    fn remove_all(&self, console: &str) -> io::Result<()>;
    /// The console profiles that have a directory: names that are valid profile ids, sorted, at
    /// most `MAX_CONSOLES`.
    fn list_consoles(&self) -> io::Result<Vec<String>>;
}

type Flush = Box<dyn Fn(&Path) -> io::Result<()> + Send + Sync>;

/// `<root>/<console profile>/<file>`: the service's StateDirectory (`/var/lib/ruya-input/profiles`),
/// directories 0700, files 0600, written under a temporary name and renamed.
pub struct DirStore {
    root: PathBuf,
    /// Flushes a directory; a test's records or refuses it.
    flush: Flush,
}

impl DirStore {
    pub fn new(root: PathBuf) -> Self {
        DirStore {
            root,
            flush: Box::new(sync_dir),
        }
    }

    fn make_dir(&self, path: &Path) -> io::Result<()> {
        let mut b = fs::DirBuilder::new();
        b.recursive(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            b.mode(0o700);
        }
        if path.is_dir() {
            return Ok(());
        }
        b.create(path)?;
        // The new directory's own entry, or a power cut takes it with what is written into it.
        match path.parent() {
            Some(parent) if !parent.as_os_str().is_empty() => (self.flush)(parent),
            _ => Ok(()),
        }
    }
}

fn sync_dir(path: &Path) -> io::Result<()> {
    ruya_fs::Dir::open(path)?.sync()
}

/// The control file `name` of a console profile's directory, whole. `None` when it is not there, or
/// is no regular file (a link is never followed). Text that is no UTF-8 is a file the parser refuses,
/// as other bad content is.
fn read_control(dir: &Path, name: &str) -> io::Result<Option<String>> {
    let path = dir.join(name);
    there(name, || {
        if !fs::symlink_metadata(&path)?.is_file() {
            return Ok(None);
        }
        let bytes = read_capped(&path, MAX_CONTROL_BYTES)?;
        if bytes.len() > MAX_CONTROL_BYTES {
            return Err(io::Error::other(format!(
                "larger than {MAX_CONTROL_BYTES} bytes"
            )));
        }
        Ok(Some(String::from_utf8(bytes).unwrap_or_default()))
    })
}

/// What `read` finds of the file `name`; `None` when it is not there (any more).
fn there<T>(name: &str, read: impl FnOnce() -> io::Result<Option<T>>) -> io::Result<Option<T>> {
    match read() {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(io::Error::new(e.kind(), format!("{name}: {e}"))),
        ok => ok,
    }
}

/// The file's bytes, one more than `cap` when it is larger.
fn read_capped(path: &Path, cap: usize) -> io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    fs::File::open(path)?
        .take(cap as u64 + 1)
        .read_to_end(&mut bytes)?;
    Ok(bytes)
}

/// The profile files among directory entries, the regular `.json` files but the control files:
/// (name, text). One that is gone meanwhile is none; one that cannot be read, an entry that cannot, or
/// more than `MAX_PROFILE_FILES` fails them all: which profile is missing would not be known. Text
/// that is no UTF-8 is an empty one, which the loader reports.
fn read_files(
    entries: impl Iterator<Item = io::Result<fs::DirEntry>>,
) -> io::Result<Vec<(String, String)>> {
    let mut out = Vec::new();
    for entry in entries {
        let entry = entry?;
        let Ok(name) = entry.file_name().into_string() else {
            continue;
        };
        let control = name == ASSIGNMENTS || name == SETTINGS;
        if control || name.starts_with('.') || !name.ends_with(".json") {
            continue;
        }
        let bytes = there(&name, || {
            // Never follow a link: only regular files count.
            if !entry.file_type()?.is_file() {
                return Ok(None);
            }
            read_capped(&entry.path(), profile::MAX_BYTES).map(Some)
        })?;
        if let Some(bytes) = bytes {
            if out.len() == MAX_PROFILE_FILES {
                return Err(io::Error::other(format!(
                    "more than {MAX_PROFILE_FILES} profile files"
                )));
            }
            out.push((name, String::from_utf8(bytes).unwrap_or_default()));
        }
    }
    Ok(out)
}

impl ProfileStore for DirStore {
    fn read_all(&self, console: &str) -> io::Result<Files> {
        let dir = self.root.join(console);
        let assignments = read_control(&dir, ASSIGNMENTS)?;
        let settings = read_control(&dir, SETTINGS)?;
        let profiles = match fs::read_dir(&dir) {
            Ok(entries) => read_files(entries)?,
            Err(e) if e.kind() == io::ErrorKind::NotFound => Vec::new(),
            Err(e) => return Err(e),
        };
        Ok(Files {
            assignments,
            settings,
            profiles,
        })
    }

    fn set_aside(&self, console: &str, name: &str) -> io::Result<String> {
        let aside = ruya_fs::move_aside(&self.root.join(console).join(name))?;
        let name = aside.file_name().unwrap_or_default();
        Ok(name.to_string_lossy().into_owned())
    }

    fn write(&self, console: &str, name: &str, text: &str) -> io::Result<()> {
        self.make_dir(&self.root)?;
        let dir = self.root.join(console);
        self.make_dir(&dir)?;
        ruya_fs::write_atomic(&dir.join(name), text.as_bytes())
    }

    fn remove(&self, console: &str, name: &str) -> io::Result<()> {
        match fs::remove_file(self.root.join(console).join(name)) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
            other => other,
        }
    }

    fn sync(&self, console: &str) -> io::Result<()> {
        not_found_ok((self.flush)(&self.root.join(console)))
    }

    fn remove_all(&self, console: &str) -> io::Result<()> {
        let dir = self.root.join(console);
        // Never follow a link: the console directory is looked at, not through.
        let meta = match fs::symlink_metadata(&dir) {
            Ok(m) => m,
            // Gone, but maybe by a removal whose flush failed: flushed again.
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                return not_found_ok((self.flush)(&self.root))
            }
            Err(e) => return Err(e),
        };
        if !meta.is_dir() {
            // A link (or a stray file) in the console directory's place: unlinked, its target
            // untouched.
            not_found_ok(fs::remove_file(&dir))?;
            return (self.flush)(&self.root);
        }
        // A real directory: std's removal works relative to open directory handles (openat and
        // unlinkat with O_NOFOLLOW on Unix since the CVE-2022-21658 fix), so a link inside, or one
        // swapped in while it runs, is unlinked and never followed.
        not_found_ok(fs::remove_dir_all(&dir))?;
        (self.flush)(&self.root)
    }

    fn list_consoles(&self) -> io::Result<Vec<String>> {
        let entries = match fs::read_dir(&self.root) {
            Ok(e) => e,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(e) => return Err(e),
        };
        let mut out = Vec::new();
        // An entry that cannot be read is skipped, not the whole list.
        for entry in entries.flatten() {
            let Ok(name) = entry.file_name().into_string() else {
                continue;
            };
            if !valid_profile_id(&name) {
                continue;
            }
            // A directory, or a link in its place (ForgetConsoleProfile unlinks it); never a file.
            if entry
                .file_type()
                .is_ok_and(|kind| kind.is_dir() || kind.is_symlink())
            {
                out.push(name);
            }
        }
        // The first MAX_CONSOLES by name, not by readdir order.
        out.sort();
        out.truncate(MAX_CONSOLES);
        Ok(out)
    }
}

/// A file or directory that is already gone is removed.
fn not_found_ok(result: io::Result<()>) -> io::Result<()> {
    match result {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        other => other,
    }
}

/// Files in memory: the default store of a `Router`, and the tests'.
#[derive(Default)]
pub struct MemStore {
    files: Mutex<BTreeMap<(String, String), String>>,
    /// Every write and remove fails while true.
    fail: AtomicBool,
    /// The console profile whose files cannot be read; "" for none.
    unreadable: Mutex<String>,
}

impl MemStore {
    /// A store that has `text` as the file `name` of `console` too.
    pub fn with(self, console: &str, name: &str, text: &str) -> Self {
        self.files()
            .insert((console.to_owned(), name.to_owned()), text.to_owned());
        self
    }

    /// From now on every write and remove fails.
    pub fn refuse_writes(&self) {
        self.fail.store(true, Ordering::Relaxed);
    }

    /// From now on the files of `console` cannot be read; "" for every console's again.
    pub fn refuse_reads_of(&self, console: &str) {
        *self.unreadable() = console.to_owned();
    }

    fn unreadable(&self) -> MutexGuard<'_, String> {
        self.unreadable
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    fn files(&self) -> MutexGuard<'_, BTreeMap<(String, String), String>> {
        self.files.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn writable(&self) -> io::Result<()> {
        if self.fail.load(Ordering::Relaxed) {
            return Err(io::Error::other("store refuses writes"));
        }
        Ok(())
    }
}

impl ProfileStore for MemStore {
    fn read_all(&self, console: &str) -> io::Result<Files> {
        if *self.unreadable() == console {
            return Err(io::Error::other("unreadable"));
        }
        let mut out = Files::default();
        for ((_, name), text) in self.files().iter().filter(|((c, _), _)| c == console) {
            match name.as_str() {
                ASSIGNMENTS => out.assignments = Some(text.clone()),
                SETTINGS => out.settings = Some(text.clone()),
                _ if name.ends_with(".json") => out.profiles.push((name.clone(), text.clone())),
                _ => {}
            }
        }
        Ok(out)
    }

    fn set_aside(&self, console: &str, name: &str) -> io::Result<String> {
        self.writable()?;
        let aside = format!("{name}{}0", ruya_fs::ASIDE);
        let mut files = self.files();
        if let Some(text) = files.remove(&(console.to_owned(), name.to_owned())) {
            files.insert((console.to_owned(), aside.clone()), text);
        }
        Ok(aside)
    }

    fn write(&self, console: &str, name: &str, text: &str) -> io::Result<()> {
        self.writable()?;
        self.files()
            .insert((console.to_owned(), name.to_owned()), text.to_owned());
        Ok(())
    }

    fn remove(&self, console: &str, name: &str) -> io::Result<()> {
        self.writable()?;
        self.files().remove(&(console.to_owned(), name.to_owned()));
        Ok(())
    }

    fn sync(&self, _console: &str) -> io::Result<()> {
        self.writable()
    }

    fn remove_all(&self, console: &str) -> io::Result<()> {
        self.writable()?;
        self.files().retain(|(c, _), _| c != console);
        Ok(())
    }

    fn list_consoles(&self) -> io::Result<Vec<String>> {
        let files = self.files();
        let consoles: BTreeSet<&String> = files.keys().map(|(c, _)| c).collect();
        Ok(consoles
            .into_iter()
            .filter(|c| valid_profile_id(c))
            .take(MAX_CONSOLES)
            .cloned()
            .collect())
    }
}

/// One row of `ListProfiles` (the profile summary of the XML).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Summary {
    pub id: String,
    pub name: String,
    pub scope: String,
    pub scope_id: String,
    pub inherits: String,
    pub builtin: bool,
    /// The console profile's assignment of its item (or all games) and `slot` names it.
    pub assigned: bool,
    /// The slot its `match` names, as `AssignProfile`'s scope_id ("" all, "family:<f>",
    /// "device:<id>").
    pub slot: String,
    pub match_family: String,
    pub match_device: String,
    /// "nintendo" when it is or names the built-in Nintendo layout, else "standard"; "" for a game's
    /// profile that names none.
    pub layout: String,
    /// Buttons this profile maps differently from its layout; for a game's profile its mappings.
    pub remapped: u32,
    /// The stick settings differ from the built-in default's; for a game's profile: it sets one.
    pub left_stick_changed: bool,
    pub right_stick_changed: bool,
    /// The profile does anything the built-in default does not; for a game's profile: it holds a
    /// value (a layout, a mapping, a setting), also one equal to what lies below.
    pub changed: bool,
}

/// What `SaveProfile` answers: status, the profile id, `path: message` lines.
pub type SaveAnswer = (Status, String, Vec<String>);

/// The profiles in force: which one each level has for each slot (06 §7.1).
type Assignments = BTreeMap<(Level, Slot), String>;

/// What a book knows of one console profile.
#[derive(Default, Clone)]
struct Shelf {
    profiles: BTreeMap<String, Profile>,
    assigned: Assignments,
    /// The Confirm button per controller (device id; RUY-603): only `South` and `East` are kept,
    /// a pad that is absent is `Family`.
    confirm: BTreeMap<String, Confirm>,
}

fn builtins() -> BTreeMap<String, Profile> {
    let button = |from: &str, to: &str| Mapping {
        from: Input::Named(from.to_owned()),
        to: Target {
            kind: "button".to_owned(),
            code: Some(to.to_owned()),
            invert: None,
            scale: None,
        },
        mode: None,
        hold_ms: None,
        turbo_hz: None,
        threshold: None,
    };
    let default = Profile {
        id: DEFAULT_ID.to_owned(),
        name: "Default".to_owned(),
        description: Some("Every button as it is on the controller.".to_owned()),
        scope: Scope::Builtin,
        inherits: None,
        matches: None,
        // A layout states all four, so that `default` can stand over `nintendo` (06 §7.1).
        mappings: Some(
            ["south", "east", "west", "north"]
                .map(|b| button(b, b))
                .to_vec(),
        ),
        layers: None,
        chords: None,
        macros: None,
        settings: None,
    };
    let nintendo = Profile {
        id: NINTENDO_ID.to_owned(),
        name: "Nintendo layout".to_owned(),
        description: Some(
            "South and east, west and north swapped, as the labels sit on a Nintendo controller."
                .to_owned(),
        ),
        mappings: Some(vec![
            button("south", "east"),
            button("east", "south"),
            button("west", "north"),
            button("north", "west"),
        ]),
        ..default.clone()
    };
    [default, nintendo]
        .into_iter()
        .map(|p| (p.id.clone(), p))
        .collect()
}

/// What a read brought: the console profile's shelf, or why there is none, and the journal's lines
/// about its files.
pub struct Loaded {
    shelf: io::Result<Shelf>,
    journal: Vec<String>,
}

impl Loaded {
    /// A read that brought nothing.
    pub fn failed(why: io::Error) -> Loaded {
        Loaded {
            shelf: Err(why),
            journal: Vec::new(),
        }
    }
}

/// Reads a console profile's files. It needs no `Book`, so nobody waits for the storage but who
/// asked. A garbled control file is set aside before anybody can write a new one; when that fails,
/// so does the read, which still says what it set aside before.
pub fn read(store: &dyn ProfileStore, console: &str) -> Loaded {
    let files = match store.read_all(console) {
        Ok(files) => files,
        Err(e) => return Loaded::failed(e),
    };
    let (shelf, mut journal, garbled) = shelve(console, files);
    for (name, why) in garbled {
        match store.set_aside(console, name) {
            Ok(aside) => journal.push(format!(
                "{console}/{name} {why}: kept as {aside}, starting without it"
            )),
            Err(e) => {
                let why = format!("{name} {why}, setting it aside: {e}");
                return Loaded {
                    shelf: Err(io::Error::new(e.kind(), why)),
                    journal,
                };
            }
        }
    }
    Loaded {
        shelf: Ok(shelf),
        journal,
    }
}

/// A control file that is no such document: its name and what is wrong.
type Garbled = (&'static str, &'static str);

pub struct Book {
    store: Arc<dyn ProfileStore>,
    shelves: BTreeMap<String, Shelf>,
    /// The console profiles a read was asked for and has not ended.
    reading: BTreeSet<String>,
    builtins: BTreeMap<String, Profile>,
    journal: Vec<String>,
    /// A write of this book failed: `settle` reads the files again.
    unsure: bool,
    /// Consoles whose last read failed and was journaled (the streak ends with a read that works).
    unreadable: BTreeSet<String>,
}

impl Default for Book {
    fn default() -> Self {
        Book::new(Arc::new(MemStore::default()))
    }
}

/// The layout `p` states: itself when it is one, else the one it names (`inherits`).
fn layout_of<'a>(p: &'a Profile, builtins: &'a BTreeMap<String, Profile>) -> Option<&'a Profile> {
    match (&p.scope, &p.inherits) {
        (Scope::Builtin, _) => Some(p),
        (_, Some(id)) => builtins.get(id),
        (_, None) => None,
    }
}

/// What a stored profile must be beyond the format: its layout is a built-in, and a game's is for an
/// item that can have controls.
fn check(p: &Profile, builtins: &BTreeMap<String, Profile>) -> Result<(), String> {
    if let Some(id) = p.inherits.as_ref().filter(|id| !builtins.contains_key(*id)) {
        return Err(format!("/inherits: no built-in profile \"{id}\""));
    }
    if Level::of(p).is_none() {
        let item = p.scope.scope_id();
        return Err(format!(
            "/scope/game_id: \"{item}\" is no game with controls of its own"
        ));
    }
    Ok(())
}

/// The one place a profile can be assigned to.
fn place_of(p: &Profile) -> Option<(Level, Slot)> {
    Some((Level::of(p)?, Slot::of(p)))
}

/// Whose controls a pad has (06 §7.1).
#[derive(Debug, Clone, Copy)]
pub struct Whose<'a> {
    pub player: &'a str,
    /// For a guest the signed-in profile ("" for none), whose controls of the game and of its app it
    /// has, but those for one device.
    pub guest_of: Option<&'a str>,
}

impl<'a> Whose<'a> {
    pub fn own(player: &'a str) -> Whose<'a> {
        Whose {
            player,
            guest_of: None,
        }
    }

    /// A player's in a session of `lead`, which a temporary guest shares.
    pub fn seat(player: &'a str, guest: bool, lead: &'a str) -> Whose<'a> {
        Whose {
            player,
            guest_of: (guest && player != lead).then_some(lead),
        }
    }
}

/// The shelf the files of a console profile make: every file is checked, one that fails is journaled
/// and not used (it stays on disk). Beside it the journal's lines, and the control files that are
/// garbled as a whole.
fn shelve(console: &str, files: Files) -> (Shelf, Vec<String>, Vec<Garbled>) {
    let mut garbled = Vec::new();
    let builtins = builtins();
    let mut journal = Vec::new();
    let mut shelf = Shelf::default();
    let mut assigned: Vec<((Level, Slot), String)> = Vec::new();
    if let Some(text) = &files.settings {
        match serde_json::from_str::<serde_json::Value>(text) {
            Ok(v) if v.is_object() => match confirm_buttons_of(console, SETTINGS, &v, &mut journal)
            {
                Ok(confirm) => shelf.confirm = confirm,
                Err(why) => garbled.push((SETTINGS, why)),
            },
            _ => garbled.push((SETTINGS, "is not a settings file")),
        }
    }
    if let Some(text) = &files.assignments {
        match levels_of(text) {
            Ok(levels) => {
                for (scope, slots) in &levels {
                    let level = Level::parse(scope);
                    for (key, id) in slots {
                        let id = id.as_str().filter(|id| profile::valid_id(id));
                        match (level.clone(), Slot::from_key(key), id) {
                            (Some(level), Some(slot), Some(id)) => {
                                assigned.push(((level, slot), id.to_owned()))
                            }
                            _ => journal.push(format!(
                                "{console}/{ASSIGNMENTS}: the slot \"{key}\" of {scope} is no assignment: not used"
                            )),
                        }
                    }
                }
            }
            Err(why) => garbled.push((ASSIGNMENTS, why)),
        }
    }
    for (name, text) in files.profiles {
        match profile::parse(&text) {
            Ok(p) if format!("{}.json", p.id) != name => journal.push(format!(
                "profile file {console}/{name} holds the id \"{}\": not used",
                p.id
            )),
            Ok(p) if p.scope == Scope::Builtin || builtins.contains_key(&p.id) => journal.push(
                format!("profile file {console}/{name} claims a built-in profile: not used"),
            ),
            Ok(p) => match check(&p, &builtins) {
                Ok(()) => {
                    shelf.profiles.insert(p.id.clone(), p);
                }
                Err(why) => journal.push(format!("profile file {console}/{name} refused: {why}")),
            },
            Err(errors) => journal.push(format!(
                "profile file {console}/{name} refused: {}",
                errors.join("; ")
            )),
        }
    }
    for ((level, slot), id) in assigned {
        let place = format!("the slot \"{}\" of {}", slot.key(), level.scope());
        match shelf.profiles.get(&id).or_else(|| builtins.get(&id)) {
            None => journal.push(format!(
                "{console}: the profile \"{id}\" of {place} does not exist"
            )),
            Some(p) if place_of(p).as_ref() != Some(&(level.clone(), slot.clone())) => journal
                .push(format!(
                    "{console}: \"{id}\" is not for {place}: not assigned"
                )),
            Some(_) => {
                shelf.assigned.insert((level, slot), id);
            }
        }
    }
    (shelf, journal, garbled)
}

type Slots = serde_json::Map<String, serde_json::Value>;

/// The assignments file's `{"global": <slots>, "items": {"<item id>": <slots>}}`, the slots of each
/// level as `{"all": "<id>", "family:<f>": "<id>", "device:<id>": "<id>"}`: every scope with its slots.
/// Both keys may be absent. An error is what is wrong with the whole.
fn levels_of(text: &str) -> Result<Vec<(String, Slots)>, &'static str> {
    const WHY: &str = "is not an assignment file";
    let Ok(serde_json::Value::Object(mut file)) = serde_json::from_str(text) else {
        return Err(WHY);
    };
    let mut levels: Slots = match file.remove("items") {
        None => Slots::new(),
        Some(serde_json::Value::Object(items)) => items,
        Some(_) => return Err(WHY),
    };
    // Only an item's id has a colon, so no item is taken for all games.
    if let Some(global) = file.remove(ALL_GAMES) {
        levels.insert(ALL_GAMES.to_owned(), global);
    }
    levels
        .into_iter()
        .map(|(scope, slots)| match slots {
            serde_json::Value::Object(slots) => Ok((scope, slots)),
            _ => Err(WHY),
        })
        .collect()
}

/// The text `levels_of` reads.
fn assignments_text(assigned: &Assignments) -> String {
    let mut global = Slots::new();
    let mut items = Slots::new();
    for ((level, slot), id) in assigned {
        let slots = match level {
            Level::AllGames => Some(&mut global),
            Level::Item(item) => items
                .entry(item.clone())
                .or_insert_with(|| Slots::new().into())
                .as_object_mut(),
        };
        if let Some(slots) = slots {
            slots.insert(slot.key(), id.as_str().into());
        }
    }
    serde_json::json!({ ALL_GAMES: global, "items": items }).to_string()
}

/// The settings file's `{"confirm_buttons": {"<device>": "south" | "east"}}` (RUY-603). A bad
/// entry is journaled and not used; "family" is the same as no entry. An error is what is wrong with
/// the whole.
fn confirm_buttons_of(
    console: &str,
    name: &str,
    v: &serde_json::Value,
    journal: &mut Vec<String>,
) -> Result<BTreeMap<String, Confirm>, &'static str> {
    let mut out = BTreeMap::new();
    match v.get("confirm_buttons") {
        None => {}
        Some(serde_json::Value::Object(pads)) => {
            for (device, mode) in pads {
                match (
                    profile::valid_device(device),
                    mode.as_str().and_then(Confirm::parse),
                ) {
                    (true, Some(Confirm::Family)) => {}
                    (true, Some(c)) => {
                        out.insert(device.clone(), c);
                    }
                    _ => journal.push(format!(
                        "{console}/{name}: the confirm button {mode} of \"{device}\" is not used"
                    )),
                }
            }
        }
        Some(_) => return Err("has confirm_buttons that are not a map"),
    }
    Ok(out)
}

impl Book {
    pub fn new(store: Arc<dyn ProfileStore>) -> Self {
        Book {
            store,
            shelves: BTreeMap::new(),
            reading: BTreeSet::new(),
            builtins: builtins(),
            journal: Vec::new(),
            unsure: false,
            unreadable: BTreeSet::new(),
        }
    }

    /// Journal lines since the last call (refused files, failed writes).
    pub fn take_journal(&mut self) -> Vec<String> {
        std::mem::take(&mut self.journal)
    }

    /// Where the files are, for the `read` that `begin_read` asks for.
    pub fn store(&self) -> Arc<dyn ProfileStore> {
        self.store.clone()
    }

    pub fn is_read(&self, console: &str) -> bool {
        self.shelves.contains_key(console)
    }

    /// Asks for a console profile's files: true when the caller must `read` them now and hand the
    /// result to `end_read`; false when they are read, or a read is under way.
    pub fn begin_read(&mut self, console: &str) -> bool {
        !self.is_read(console) && self.reading.insert(console.to_owned())
    }

    /// The end of the read that `begin_read` asked for: false when the files could not be read. A
    /// console profile that cannot be read is journaled once per failure streak: the shell may ask
    /// for it again and again.
    pub fn end_read(&mut self, console: &str, read: Loaded) -> bool {
        self.reading.remove(console);
        self.journal.extend(read.journal);
        match read.shelf {
            Ok(shelf) => {
                self.unreadable.remove(console);
                self.shelves.insert(console.to_owned(), shelf);
                true
            }
            Err(e) => {
                if self.unreadable.insert(console.to_owned()) {
                    self.journal
                        .push(format!("reading the profiles of {console} failed: {e}"));
                }
                false
            }
        }
    }

    /// A book of its own with a copy of the shelf of `console` alone: its changes write the files
    /// while this book is in use, and `adopt` takes the result.
    pub fn draft(&self, console: &str) -> Book {
        let shelf = self.shelves.get(console).cloned();
        Book {
            shelves: shelf.map(|s| (console.to_owned(), s)).into_iter().collect(),
            builtins: self.builtins.clone(),
            ..Book::new(self.store.clone())
        }
    }

    /// After a change: when a write of it failed, the shelf of `console` is what the files say now.
    /// When they cannot be read it stays as the change left it.
    pub fn settle(&mut self, console: &str) {
        if !std::mem::take(&mut self.unsure) {
            return;
        }
        let read = read(&*self.store, console);
        self.journal.extend(read.journal);
        match read.shelf {
            Ok(shelf) => {
                self.shelves.insert(console.to_owned(), shelf);
            }
            Err(e) => self.journal.push(format!(
                "reading the profiles of {console} again failed: {e}"
            )),
        }
    }

    /// Takes the shelf of `console` as `draft` left it (none: forgotten), and its journal; true
    /// when its profiles or assignments are others than this book had (not the Confirm choices).
    pub fn adopt(&mut self, console: &str, mut draft: Book) -> bool {
        let shelf = draft.shelves.remove(console);
        let controls = |s: Option<&Shelf>| s.map(|s| (s.profiles.clone(), s.assigned.clone()));
        let changed = controls(self.shelves.get(console)) != controls(shelf.as_ref());
        match shelf {
            Some(shelf) => self.shelves.insert(console.to_owned(), shelf),
            None => self.shelves.remove(console),
        };
        self.journal.append(&mut draft.journal);
        changed
    }

    /// A write that failed: journaled, and the files are read again (`settle`).
    fn not_written(&mut self, line: String) -> Status {
        self.unsure = true;
        self.journal.push(line);
        Status::Failed
    }

    /// The whole of a read at once.
    #[cfg(test)]
    pub fn read_now(&mut self, console: &str) {
        if self.begin_read(console) {
            let read = read(&*self.store, console);
            self.end_read(console, read);
        }
    }

    /// What reads or changes a console profile's profiles needs them read (`failed`).
    fn loaded(&self, console: &str) -> Result<(), Status> {
        if self.is_read(console) {
            Ok(())
        } else {
            Err(Status::Failed)
        }
    }

    /// A controller's Confirm button for the console profile (06 section 11.2, RUY-603): `Family`
    /// for a pad with no choice and for a console profile that is not read.
    pub fn confirm_button(&self, console: &str, device: &str) -> Confirm {
        self.shelf(console)
            .confirm
            .get(device)
            .copied()
            .unwrap_or(Confirm::Family)
    }

    /// `GetConfirmButtons`: every pad with a choice (device id -> `South` | `East`).
    pub fn confirm_buttons(&self, console: &str) -> Result<BTreeMap<String, Confirm>, Status> {
        self.loaded(console)?;
        Ok(self.shelf(console).confirm.clone())
    }

    /// `SetConfirmButton` for one pad: the whole settings document is written before it applies (a
    /// refused write changes nothing); `Family` removes the pad's entry.
    pub fn set_confirm_button(&mut self, console: &str, device: &str, mode: Confirm) -> Status {
        if let Err(status) = self.loaded(console) {
            return status;
        }
        let mut next = self.shelf(console).confirm.clone();
        if mode == Confirm::Family {
            next.remove(device);
        } else {
            next.insert(device.to_owned(), mode);
        }
        let pads: serde_json::Map<String, serde_json::Value> = next
            .iter()
            .map(|(d, m)| (d.clone(), serde_json::Value::from(m.as_str())))
            .collect();
        let text = serde_json::json!({ "confirm_buttons": pads });
        if let Err(e) = self.store.write(console, SETTINGS, &text.to_string()) {
            return self.not_written(format!("saving the settings of {console} failed: {e}"));
        }
        if let Some(shelf) = self.shelves.get_mut(console) {
            shelf.confirm = next;
        }
        Status::Ok
    }

    /// The console profile's shelf; an empty one while it is not read.
    fn shelf(&self, console: &str) -> &Shelf {
        static EMPTY: std::sync::OnceLock<Shelf> = std::sync::OnceLock::new();
        self.shelves
            .get(console)
            .unwrap_or_else(|| EMPTY.get_or_init(Shelf::default))
    }

    fn profile<'a>(&'a self, console: &str, id: &str) -> Option<&'a Profile> {
        self.shelf(console)
            .profiles
            .get(id)
            .or_else(|| self.builtins.get(id))
    }

    /// The profiles that apply, most specific first, with what each stands on: under a profile the
    /// layout it names, under all of them `default`.
    fn chain<'a>(&'a self, applying: Vec<&'a Profile>) -> Vec<&'a Profile> {
        let mut chain = Vec::new();
        for p in applying {
            chain.push(p);
            chain.extend(layout_of(p, &self.builtins).filter(|layout| layout.id != p.id));
        }
        if chain.last().is_none_or(|p| p.id != DEFAULT_ID) {
            chain.extend(self.builtins.get(DEFAULT_ID));
        }
        chain
    }

    /// A profile over `default` alone: what a profile for all games gives.
    fn alone(&self, p: &Profile) -> Resolved {
        Resolved::merge(self.chain(vec![p]).into_iter().rev())
    }

    fn summary(&self, console: &str, p: &Profile) -> Summary {
        let shelf = self.shelf(console);
        let m = p.matches.clone().unwrap_or_default();
        let place = place_of(p);
        let layout = layout_of(p, &self.builtins).map_or("", |l| match l.id.as_str() {
            DEFAULT_ID => STANDARD,
            layout => layout,
        });
        let mut s = Summary {
            id: p.id.clone(),
            name: p.name.clone(),
            scope: p.scope.kind().to_owned(),
            scope_id: p.scope.scope_id().to_owned(),
            inherits: p.inherits.clone().unwrap_or_default(),
            builtin: p.scope == Scope::Builtin,
            assigned: place.is_some_and(|place| shelf.assigned.get(&place) == Some(&p.id)),
            slot: Slot::of(p).scope_id(),
            match_family: m.family.unwrap_or_default(),
            match_device: m.device.unwrap_or_default(),
            layout: layout.to_owned(),
            remapped: 0,
            left_stick_changed: false,
            right_stick_changed: false,
            changed: false,
        };
        if let Scope::Game(_) = p.scope {
            // What lies below differs per pad and player: what the profile itself holds counts.
            let settings = p.settings.clone().unwrap_or_default();
            let holds = |s: &Option<Stick>| s.as_ref().is_some_and(Stick::holds_a_value);
            let from: BTreeSet<&Input> = p.mappings.iter().flatten().map(|m| &m.from).collect();
            s.remapped = from.len() as u32;
            s.left_stick_changed = holds(&settings.left_stick);
            s.right_stick_changed = holds(&settings.right_stick);
            s.changed = p.inherits.is_some() || !from.is_empty() || settings.holds_a_value();
            return s;
        }
        if s.layout.is_empty() {
            s.layout = STANDARD.to_owned();
        }
        let resolved = self.alone(p);
        let engine = Engine::compile(&resolved);
        let under = match layout_of(p, &self.builtins) {
            Some(layout) if layout.id != p.id => Engine::compile(&self.alone(layout)),
            _ => Engine::default(),
        };
        s.remapped = engine.buttons_differing(&under) as u32;
        s.left_stick_changed = resolved.left != StickSettings::default();
        s.right_stick_changed = resolved.right != StickSettings::default();
        s.changed = engine != Engine::default();
        s
    }

    /// `ListProfiles`: the built-ins, then the stored profiles by id.
    pub fn list(&self, console: &str) -> Result<Vec<Summary>, Status> {
        self.loaded(console)?;
        let shelf = self.shelf(console);
        Ok(self
            .builtins
            .values()
            .chain(shelf.profiles.values())
            .map(|p| self.summary(console, p))
            .collect())
    }

    /// `GetProfile`: the profile as stored (only what it sets).
    pub fn get(&self, console: &str, id: &str) -> Result<String, Status> {
        self.loaded(console)?;
        self.profile(console, id)
            .map(Profile::to_json)
            .ok_or(Status::UnknownProfile)
    }

    /// `ValidateProfile`: the file on its own (its parent is checked at `SaveProfile`).
    pub fn validate(text: &str) -> (Status, Vec<String>) {
        match profile::parse(text) {
            Ok(_) => (Status::Ok, Vec::new()),
            Err(errors) => (Status::Invalid, errors),
        }
    }

    /// `SaveProfile`: creates or replaces a stored profile.
    pub fn save(&mut self, console: &str, text: &str) -> SaveAnswer {
        let refuse = |status, id: &str, line: String| (status, id.to_owned(), vec![line]);
        let p = match profile::parse(text) {
            Ok(p) => p,
            Err(errors) => return (Status::Invalid, String::new(), errors),
        };
        if let Err(status) = self.loaded(console) {
            return (status, String::new(), Vec::new());
        }
        let id = p.id.clone();
        if self.builtins.contains_key(&id) {
            return refuse(
                Status::NotAllowed,
                &id,
                format!("/id: \"{id}\" is a built-in profile"),
            );
        }
        if p.scope == Scope::Builtin {
            return refuse(
                Status::NotAllowed,
                &id,
                "/scope: only the console has built-in profiles".to_owned(),
            );
        }
        let shelf = self.shelf(console);
        if !shelf.profiles.contains_key(&id) && shelf.profiles.len() >= MAX_PROFILES {
            return refuse(
                Status::Full,
                &id,
                format!("/: at most {MAX_PROFILES} profiles per console profile"),
            );
        }
        if let Err(why) = check(&p, &self.builtins) {
            return refuse(Status::Invalid, &id, why);
        }
        // The console writes a profile wider than it may have come; one it could not read back at
        // the next start is refused.
        let stored = p.to_json();
        if stored.len() > profile::MAX_BYTES {
            return refuse(
                Status::TooLarge,
                &id,
                format!(
                    "/: {} bytes as the console stores it, larger than {} bytes",
                    stored.len(),
                    profile::MAX_BYTES
                ),
            );
        }
        // An assigned profile that is for another place now leaves its old one, before it is
        // written: an assignment left behind would come into force when the profile moves back.
        let own = place_of(&p);
        let mut assigned = self.shelf(console).assigned.clone();
        let before = assigned.len();
        assigned.retain(|place, a| *a != id || Some(place) == own.as_ref());
        if assigned.len() != before {
            let status = self.write_assignments(console, assigned);
            if status != Status::Ok {
                return (status, id, Vec::new());
            }
        }
        if let Err(e) = self.store.write(console, &format!("{id}.json"), &stored) {
            let line = format!("saving profile {console}/{id} failed: {e}");
            return (self.not_written(line), id, Vec::new());
        }
        if let Some(shelf) = self.shelves.get_mut(console) {
            shelf.profiles.insert(id.clone(), p);
        }
        (Status::Ok, id, Vec::new())
    }

    /// `DeleteProfile`.
    pub fn delete(&mut self, console: &str, id: &str) -> Status {
        if let Err(status) = self.loaded(console) {
            return status;
        }
        if self.builtins.contains_key(id) {
            return Status::NotAllowed;
        }
        if !self.shelf(console).profiles.contains_key(id) {
            return Status::UnknownProfile;
        }
        let mut assigned = self.shelf(console).assigned.clone();
        let before = assigned.len();
        assigned.retain(|_, a| a != id);
        if assigned.len() != before {
            let status = self.write_assignments(console, assigned);
            if status != Status::Ok {
                return status;
            }
        }
        match self.remove_profile(console, id) {
            Status::Ok => self.sync_removals(console),
            failed => failed,
        }
    }

    /// The one flush of a console profile's directory after its removals.
    fn sync_removals(&mut self, console: &str) -> Status {
        match self.store.sync(console) {
            Ok(()) => Status::Ok,
            Err(e) => self.not_written(format!(
                "saving the removal of profiles of {console} failed: {e}"
            )),
        }
    }

    /// Removes the file of a profile that no assignment names any more.
    fn remove_profile(&mut self, console: &str, id: &str) -> Status {
        if let Err(e) = self.store.remove(console, &format!("{id}.json")) {
            return self.not_written(format!("deleting profile {console}/{id} failed: {e}"));
        }
        if let Some(shelf) = self.shelves.get_mut(console) {
            shelf.profiles.remove(id);
        }
        Status::Ok
    }

    /// `ForgetItemControls` for one console profile: every profile and assignment of `item` goes. The
    /// assignments go first, so an error leaves at most files that do not apply. The directory is
    /// flushed at the end also with nothing to remove: a repeat after a failed flush.
    pub fn forget_item(&mut self, console: &str, item: &str) -> Status {
        if let Err(status) = self.loaded(console) {
            return status;
        }
        let shelf = self.shelf(console);
        let theirs = |p: &&Profile| p.scope == Scope::Game(item.to_owned());
        let ids: Vec<String> = shelf
            .profiles
            .values()
            .filter(theirs)
            .map(|p| p.id.clone())
            .collect();
        let mut assigned = shelf.assigned.clone();
        let before = assigned.len();
        assigned.retain(|(level, _), _| level.scope() != item);
        if assigned.len() != before {
            let status = self.write_assignments(console, assigned);
            if status != Status::Ok {
                return status;
            }
        }
        let mut status = Status::Ok;
        for id in ids {
            if self.remove_profile(console, &id) != Status::Ok {
                status = Status::Failed;
            }
        }
        match self.sync_removals(console) {
            Status::Ok => status,
            failed => failed,
        }
    }

    /// The items the console profile has controls for: those of its profiles of a game. An
    /// assignment names one of them (`shelve` keeps no other), so it adds none.
    pub fn items(&self, console: &str) -> Result<BTreeSet<String>, Status> {
        self.loaded(console)?;
        let items = self.shelf(console).profiles.values();
        Ok(items
            .filter_map(|p| match &p.scope {
                Scope::Game(item) => Some(item.clone()),
                Scope::Builtin | Scope::Global => None,
            })
            .collect())
    }

    /// `ForgetConsoleProfile` (RUY-468): the console profile's directory goes, and what was read
    /// of it; the next read finds an empty store. `console` need not be a profile account (it is
    /// gone), only a valid id ("invalid", nothing touched). A failed removal still drops the shelf:
    /// part of the directory may be gone.
    pub fn forget(&mut self, console: &str) -> Status {
        if !valid_profile_id(console) {
            return Status::Invalid;
        }
        let removed = self.store.remove_all(console);
        self.shelves.remove(console);
        match removed {
            Ok(()) => Status::Ok,
            Err(e) => {
                self.journal.push(format!(
                    "removing the controller profiles of {console} failed: {e}"
                ));
                Status::Failed
            }
        }
    }

    /// `StoredConsoleProfiles`: the console profiles with a directory.
    pub fn stored_consoles(&mut self) -> Result<Vec<String>, Status> {
        self.store.list_consoles().map_err(|e| {
            self.journal.push(format!(
                "listing the console profiles' directories failed: {e}"
            ));
            Status::Failed
        })
    }

    /// Writes the assignments (`assignments_text`), whole, before they apply; more than can be read back
    /// are refused.
    fn write_assignments(&mut self, console: &str, assigned: Assignments) -> Status {
        let text = assignments_text(&assigned);
        if text.len() > MAX_CONTROL_BYTES {
            return Status::Full;
        }
        if let Err(e) = self.store.write(console, ASSIGNMENTS, &text) {
            return self.not_written(format!("saving the assignments of {console} failed: {e}"));
        }
        if let Some(shelf) = self.shelves.get_mut(console) {
            shelf.assigned = assigned;
        }
        Status::Ok
    }

    /// `AssignProfile`: `scope` says for what (`Level::parse`), `scope_id` for which controllers
    /// (`Slot::parse`), one place at a time. The profile must be for that place.
    pub fn assign(&mut self, console: &str, scope: &str, scope_id: &str, id: &str) -> Status {
        let Some(place) = Level::parse(scope).zip(Slot::parse(scope_id)) else {
            return Status::Invalid;
        };
        if let Err(status) = self.loaded(console) {
            return status;
        }
        let mut assigned = self.shelf(console).assigned.clone();
        if id.is_empty() {
            assigned.remove(&place);
        } else {
            match self.profile(console, id) {
                None => return Status::UnknownProfile,
                Some(p) if place_of(p).as_ref() != Some(&place) => return Status::Invalid,
                Some(_) => assigned.insert(place, id.to_owned()),
            };
        }
        self.write_assignments(console, assigned)
    }

    /// The profile that speaks for `level` on a pad (`family`, stable id `device`; "" for none): the
    /// one of its device's slot, else its family's, else all controllers'. One counts only while it is
    /// for that place and fits the pad.
    fn applying(
        &self,
        console: &str,
        level: &Level,
        family: &str,
        device: &str,
    ) -> Option<&Profile> {
        let shelf = self.shelf(console);
        let fits = |p: &Profile| match &p.matches {
            None => true,
            Some(m) => {
                m.family.as_deref().is_none_or(|f| f == family)
                    && m.device.as_deref().is_none_or(|d| d == device)
            }
        };
        Slot::of_pad(family, device).into_iter().find_map(|slot| {
            let place = (level.clone(), slot);
            let p = self.profile(console, shelf.assigned.get(&place)?)?;
            (place_of(p).as_ref() == Some(&place) && fits(p)).then_some(p)
        })
    }

    /// What applies to a pad while `running` runs, most specific first: one profile per level at most
    /// (06 §7.1).
    fn stack(&self, whose: Whose, running: &Running, family: &str, device: &str) -> Vec<&Profile> {
        let (theirs, their_device) = match whose.guest_of {
            None => (whose.player, device),
            Some(lead) => (lead, ""),
        };
        let items = running
            .levels()
            .iter()
            .filter_map(|level| self.applying(theirs, level, family, their_device));
        let all = self.applying(whose.player, &Level::AllGames, family, device);
        items.chain(all).collect()
    }

    /// `GetEffectiveProfile`: what applies as one document (`Resolved::document`), and its chain, most
    /// specific first.
    pub fn effective(
        &self,
        whose: Whose,
        running: &Running,
        family: &str,
        device: &str,
    ) -> Result<(String, Vec<String>), Status> {
        for console in [Some(whose.player), whose.guest_of.filter(|p| !p.is_empty())] {
            console.map_or(Ok(()), |console| self.loaded(console))?;
        }
        Ok(self.document(self.stack(whose, running, family, device)))
    }

    /// `GetEffectiveProfile` for a first-party app, whose pads ignore the assignments (RUY-1789):
    /// the built-in `default`, as the router runs it for that app.
    pub fn effective_default(&self, console: &str) -> Result<(String, Vec<String>), Status> {
        self.loaded(console)?;
        Ok(self.document(Vec::new()))
    }

    fn document(&self, applying: Vec<&Profile>) -> (String, Vec<String>) {
        let chain = self.chain(applying);
        let layout = chain.iter().find_map(|p| layout_of(p, &self.builtins));
        let layout = layout.map_or(DEFAULT_ID, |l| l.id.as_str());
        let document = Resolved::merge(chain.iter().copied().rev()).document(chain[0], layout);
        let ids = chain.iter().map(|p| p.id.clone()).collect();
        (document.to_json(), ids)
    }

    /// The engine of a pad while `running` runs (the default one while the profiles are not read).
    pub fn engine_for(
        &self,
        whose: Whose,
        running: &Running,
        family: &str,
        device: &str,
    ) -> Engine {
        let chain = self.chain(self.stack(whose, running, family, device));
        Engine::compile(&Resolved::merge(chain.into_iter().rev()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn profile(id: &str, extra: &str) -> String {
        let extra = if extra.is_empty() {
            String::new()
        } else {
            format!(",{extra}")
        };
        format!(
            r#"{{"schema_version":1,"id":"{id}","name":"{id}","scope":{{"type":"global"}}{extra}}}"#
        )
    }

    /// A book on `store` with the profiles of p1 and p2 read.
    fn opened(store: impl ProfileStore + 'static) -> Book {
        let mut b = Book::new(Arc::new(store));
        b.read_now("p1");
        b.read_now("p2");
        b
    }

    fn book() -> Book {
        opened(MemStore::default())
    }

    /// The engine of p1's own pad over all games.
    fn engine(b: &Book, family: &str, device: &str) -> Engine {
        b.engine_for(Whose::own("p1"), &Running::default(), family, device)
    }

    /// `GetEffectiveProfile` of p1 over all games.
    fn effective(b: &Book, family: &str, device: &str) -> (String, Vec<String>) {
        b.effective(Whose::own("p1"), &Running::default(), family, device)
            .unwrap()
    }

    /// p1's profiles, read first if they are not.
    fn ids(b: &mut Book) -> Vec<String> {
        b.read_now("p1");
        b.list("p1").unwrap().into_iter().map(|s| s.id).collect()
    }

    #[test]
    fn the_builtins_are_listed_and_cannot_be_changed() {
        let mut b = book();
        let list = b.list("p1").unwrap();
        assert_eq!(list.len(), 2);
        assert_eq!((list[0].id.as_str(), list[0].builtin), ("default", true));
        assert_eq!(list[1].id, "nintendo");
        assert_eq!(list[1].layout, "nintendo");
        assert_eq!(list[1].remapped, 4);
        assert!(list[1].changed && !list[0].changed);
        assert_eq!(b.delete("p1", "default"), Status::NotAllowed);
        assert_eq!(b.delete("p1", "nintendo"), Status::NotAllowed);
        let (status, _, errors) = b.save("p1", &profile("default", ""));
        assert_eq!(status, Status::NotAllowed);
        assert_eq!(errors, vec!["/id: \"default\" is a built-in profile"]);
        let builtin_scope = profile("mine", "").replace("global", "builtin");
        assert_eq!(b.save("p1", &builtin_scope).0, Status::NotAllowed);
        // The built-ins are valid profiles of the public format.
        for id in ["default", "nintendo"] {
            let text = b.get("p1", id).unwrap();
            assert_eq!(Book::validate(&text), (Status::Ok, vec![]), "{id}");
        }
    }

    #[test]
    fn the_controls_prefix_is_for_global_profiles() {
        let game = |id: &str| {
            profile(id, "").replace(
                r#"{"type":"global"}"#,
                r#"{"type":"game","game_id":"quake"}"#,
            )
        };
        let (status, errors) = Book::validate(&game("controls-device-x"));
        assert_eq!(status, Status::Invalid);
        assert_eq!(
            errors,
            vec!["/id: the \"controls-\" prefix is reserved for global profiles"]
        );
        let mut b = book();
        let (status, _, errors) = b.save("p1", &game("controls-device-x"));
        assert_eq!((status, errors.len()), (Status::Invalid, 1));
        assert_eq!(
            b.get("p1", "controls-device-x"),
            Err(Status::UnknownProfile)
        );
        assert_eq!(Book::validate(&game("my-quake")).0, Status::Ok);
        assert_eq!(Book::validate(&profile("controls-all", "")).0, Status::Ok);
        assert_eq!(b.save("p1", &profile("controls-all", "")).0, Status::Ok);
    }

    #[test]
    fn save_get_and_delete() {
        let mut b = book();
        let text = profile(
            "mine",
            r#""mappings":[{"from":"south","to":{"type":"button","code":"west"}}]"#,
        );
        assert_eq!(b.save("p1", &text), (Status::Ok, "mine".into(), vec![]));
        assert_eq!(ids(&mut b), ["default", "nintendo", "mine"]);
        let stored = b.get("p1", "mine").unwrap();
        assert_eq!(
            profile::parse(&stored).unwrap(),
            profile::parse(&text).unwrap()
        );
        assert_eq!(b.get("p1", "nope"), Err(Status::UnknownProfile));
        assert!(
            b.list("p2").unwrap().iter().all(|s| s.id != "mine"),
            "per console profile"
        );
        assert_eq!(b.delete("p1", "mine"), Status::Ok);
        assert_eq!(b.delete("p1", "mine"), Status::UnknownProfile);
        assert_eq!(ids(&mut b), ["default", "nintendo"]);
    }

    #[test]
    fn a_bad_file_is_refused_with_its_reasons() {
        let mut b = book();
        let (status, id, errors) = b.save(
            "p1",
            r#"{"schema_version":1,"id":"x","name":"","scope":{"type":"global"},"script":1}"#,
        );
        assert_eq!((status, id.as_str()), (Status::Invalid, ""));
        assert!(
            errors.iter().any(|e| e.starts_with("/name: ")),
            "{errors:?}"
        );
        assert!(
            errors.iter().any(|e| e.contains("unknown field script")),
            "{errors:?}"
        );
        let (status, errors) = Book::validate(&"x".repeat(profile::MAX_BYTES + 1));
        assert_eq!(status, Status::Invalid);
        assert!(errors[0].contains("larger than 65536 bytes"));
    }

    #[test]
    fn a_profile_names_a_built_in_layout_and_nothing_else() {
        let mut b = book();
        assert_eq!(b.save("p1", &profile("a", "")).0, Status::Ok);
        for parent in ["ghost", "a", "b"] {
            let text = profile("b", &format!(r#""inherits":"{parent}""#));
            let (status, _, errors) = b.save("p1", &text);
            assert_eq!(status, Status::Invalid);
            let line = format!("/inherits: no built-in profile \"{parent}\"");
            assert_eq!(errors, [line]);
        }
        for layout in ["default", "nintendo"] {
            let text = profile("b", &format!(r#""inherits":"{layout}""#));
            assert_eq!(b.save("p1", &text).0, Status::Ok);
        }
    }

    /// Each layout says where the four face buttons go, and nothing else (06 §7.1).
    #[test]
    fn a_layout_states_the_four_face_buttons() {
        for layout in builtins().values() {
            let mut from: Vec<&str> = Vec::new();
            for m in layout.mappings.iter().flatten() {
                match &m.from {
                    Input::Named(name) => from.push(name),
                    raw => panic!("{raw:?}"),
                }
            }
            from.sort();
            assert_eq!(from, ["east", "north", "south", "west"], "{}", layout.id);
            assert_eq!(layout.settings, None);
        }
    }

    /// A profile that is allowed as it comes, and too large as the console writes it, would be gone
    /// at the next start.
    #[test]
    fn a_profile_that_could_not_be_read_back_is_refused() {
        let mapping = r#"{"from":"south","to":{"type":"none"}}"#;
        let layers: Vec<String> = (0..8)
            .map(|n| {
                let mappings = vec![mapping; 200].join(",");
                format!(r#"{{"id":"l{n}","activation":"toggle","mappings":[{mappings}]}}"#)
            })
            .collect();
        let text = profile("wide", &format!(r#""layers":[{}]"#, layers.join(",")));
        assert_eq!(Book::validate(&text).0, Status::Ok);
        let mut b = book();
        let (status, _, errors) = b.save("p1", &text);
        assert_eq!(status, Status::TooLarge);
        assert!(errors[0].contains("as the console stores it"), "{errors:?}");
        assert_eq!(ids(&mut b), ["default", "nintendo"]);
    }

    #[test]
    fn the_global_assignment_applies_by_match() {
        let mut b = book();
        let swapped = r#""mappings":[{"from":"south","to":{"type":"button","code":"east"}}]"#;
        b.save(
            "p1",
            &profile(
                "ps",
                &format!(r#"{swapped},"match":{{"family":"playstation"}}"#),
            ),
        );
        let pad = |b: &mut Book, family: &str, device: &str| engine(b, family, device);
        assert_eq!(
            pad(&mut b, "playstation", "x"),
            Engine::default(),
            "not assigned yet"
        );
        assert_eq!(
            b.assign("p1", "global", "", "ps"),
            Status::Invalid,
            "its match names the family's slot, not all controllers'"
        );
        assert_eq!(
            b.assign("p1", "global", "family:playstation", "ps"),
            Status::Ok
        );
        assert_ne!(pad(&mut b, "playstation", "x"), Engine::default());
        assert_eq!(
            pad(&mut b, "xbox", "x"),
            Engine::default(),
            "another family"
        );
        let (json, chain) = effective(&b, "playstation", "x");
        assert_eq!(chain, ["ps", "default"]);
        assert!(json.contains("\"inner_deadzone\": 0.08"), "{json}");
        let (_, chain) = effective(&b, "xbox", "x");
        assert_eq!(chain, ["default"]);
        // One device.
        b.save(
            "p1",
            &profile(
                "one",
                &format!(r#"{swapped},"match":{{"device":"usb-1-2-abc"}}"#),
            ),
        );
        assert_eq!(
            b.assign("p1", "global", "device:usb-1-2-abc", "one"),
            Status::Ok
        );
        assert_ne!(pad(&mut b, "xbox", "usb-1-2-abc"), Engine::default());
        assert_eq!(pad(&mut b, "xbox", "usb-1-2-abd"), Engine::default());
        // A built-in as the global profile of all controllers; "" empties that slot.
        assert_eq!(b.assign("p1", "global", "", "nintendo"), Status::Ok);
        assert!(b
            .list("p1")
            .unwrap()
            .iter()
            .any(|s| s.id == "nintendo" && s.assigned && s.slot.is_empty()));
        assert_eq!(b.assign("p1", "global", "", ""), Status::Ok);
        assert_eq!(
            b.assign("p1", "global", "family:playstation", ""),
            Status::Ok
        );
        assert_eq!(
            b.assign("p1", "global", "device:usb-1-2-abc", ""),
            Status::Ok
        );
        assert!(b.list("p1").unwrap().iter().all(|s| !s.assigned));
        // Refusals.
        assert_eq!(b.assign("p1", "global", "", "nope"), Status::UnknownProfile);
        assert_eq!(b.assign("p1", "global", "x", "ps"), Status::Invalid);
        assert_eq!(
            b.assign("p1", "game", "org.example.Game", "ps"),
            Status::Invalid
        );
        let game = r#"{"schema_version":1,"id":"g","name":"G","scope":{"type":"game","game_id":"flatpak:org.example.Game"}}"#;
        assert_eq!(b.save("p1", game).0, Status::Ok);
        assert_eq!(b.assign("p1", "global", "", "g"), Status::Invalid);
        // Deleting the assigned profile removes the assignment.
        b.assign("p1", "global", "family:playstation", "ps");
        b.delete("p1", "ps");
        assert_eq!(effective(&b, "playstation", "x").1, ["default"]);
    }

    /// The files of p1 as the store has them, by name.
    fn files(b: &Book) -> BTreeMap<String, String> {
        let all = b.store.read_all("p1").unwrap();
        let control = [(ASSIGNMENTS, all.assignments), (SETTINGS, all.settings)];
        control
            .into_iter()
            .filter_map(|(name, text)| Some((name.to_owned(), text?)))
            .chain(all.profiles)
            .collect()
    }

    /// The engine a profile compiles to on its own (what a pad that it applies to gets).
    fn engine_of(b: &Book, id: &str) -> Engine {
        Engine::compile(&b.alone(b.profile("p1", id).unwrap()))
    }

    fn swap_to(id: &str, to: &str, matches: &str) -> String {
        let m = if matches.is_empty() {
            String::new()
        } else {
            format!(r#","match":{matches}"#)
        };
        profile(
            id,
            &format!(
                r#""mappings":[{{"from":"south","to":{{"type":"button","code":"{to}"}}}}]{m}"#
            ),
        )
    }

    // RUY-545: pad A (a DualSense) has its own profile, pad B (a Nintendo pad) its family's; each
    // pad gets its own, and emptying one slot leaves the other.
    #[test]
    fn each_pad_takes_the_profile_of_its_most_specific_slot() {
        const A: &str = "bluetooth-054c-0ce6-3f2a9c41d0b7";
        const B: &str = "bluetooth-057e-2009-b7c0e1f2a3d4";
        let mut b = book();
        assert_eq!(
            b.save(
                "p1",
                &swap_to("a", "east", &format!(r#"{{"device":"{A}"}}"#))
            )
            .0,
            Status::Ok
        );
        assert_eq!(
            b.save("p1", &swap_to("n", "west", r#"{"family":"nintendo"}"#))
                .0,
            Status::Ok
        );
        assert_eq!(b.save("p1", &swap_to("every", "north", "")).0, Status::Ok);
        assert_eq!(
            b.assign("p1", "global", &format!("device:{A}"), "a"),
            Status::Ok
        );
        assert_eq!(b.assign("p1", "global", "family:nintendo", "n"), Status::Ok);
        let (ea, en) = (engine_of(&b, "a"), engine_of(&b, "n"));
        assert_ne!(ea, en);
        assert_eq!(engine(&b, "playstation", A), ea, "A: its device's");
        assert_eq!(engine(&b, "nintendo", B), en, "B: its family's");
        assert_eq!(
            engine(&b, "nintendo", A),
            ea,
            "the device's slot over the family's"
        );
        assert_eq!(
            engine(&b, "xbox", "usb-045e-0b12-8e01c2d4a9f3"),
            Engine::default(),
            "a third pad: nothing applies"
        );
        assert_eq!(effective(&b, "playstation", A).1, ["a", "default"]);
        assert_eq!(effective(&b, "nintendo", B).1, ["n", "default"]);
        // All controllers' slot is under both.
        assert_eq!(b.assign("p1", "global", "", "every"), Status::Ok);
        let every = engine_of(&b, "every");
        assert_eq!(engine(&b, "xbox", "usb-045e-0b12-8e01c2d4a9f3"), every);
        assert_eq!(engine(&b, "playstation", A), ea);
        assert_eq!(engine(&b, "nintendo", B), en);
        let slots = |b: &mut Book| -> Vec<(String, String)> {
            b.list("p1")
                .unwrap()
                .into_iter()
                .filter(|s| s.assigned)
                .map(|s| (s.slot, s.id))
                .collect()
        };
        assert_eq!(
            slots(&mut b),
            [
                (format!("device:{A}"), "a".to_owned()),
                ("".to_owned(), "every".to_owned()),
                ("family:nintendo".to_owned(), "n".to_owned())
            ]
        );
        // Emptying the family's slot leaves the device's and all controllers'.
        assert_eq!(b.assign("p1", "global", "family:nintendo", ""), Status::Ok);
        assert_eq!(engine(&b, "playstation", A), ea, "A keeps its own");
        assert_eq!(engine(&b, "nintendo", B), every, "B falls to all");
        // Emptying a slot that is already empty is "ok" and changes nothing.
        assert_eq!(b.assign("p1", "global", "family:nintendo", ""), Status::Ok);
        assert_eq!(engine(&b, "nintendo", B), every);
        assert_eq!(engine(&b, "playstation", A), ea);
        assert_eq!(b.assign("p1", "global", "", ""), Status::Ok);
        assert_eq!(engine(&b, "nintendo", B), Engine::default());
        assert_eq!(engine(&b, "playstation", A), ea);
        // Assigning one slot replaces only that slot's profile.
        assert_eq!(
            b.save("p1", &swap_to("n2", "north", r#"{"family":"nintendo"}"#))
                .0,
            Status::Ok
        );
        assert_eq!(b.assign("p1", "global", "family:nintendo", "n"), Status::Ok);
        assert_eq!(
            b.assign("p1", "global", "family:nintendo", "n2"),
            Status::Ok
        );
        assert_eq!(engine(&b, "nintendo", B), engine_of(&b, "n2"));
        assert_eq!(engine(&b, "playstation", A), ea);
    }

    #[test]
    fn a_slot_takes_only_a_profile_whose_match_names_it() {
        const A: &str = "usb-1-2-abc";
        let mut b = book();
        b.save(
            "p1",
            &swap_to("a", "east", &format!(r#"{{"device":"{A}"}}"#)),
        );
        b.save("p1", &swap_to("n", "west", r#"{"family":"nintendo"}"#));
        b.save("p1", &swap_to("plain", "west", ""));
        b.save(
            "p1",
            &swap_to(
                "both",
                "west",
                &format!(r#"{{"family":"xbox","device":"{A}"}}"#),
            ),
        );
        for (scope_id, id) in [
            ("", "a"),
            ("", "n"),
            ("family:xbox", "n"),
            ("family:nintendo", "a"),
            ("family:nintendo", "plain"),
            (&*format!("device:{A}"), "n"),
            ("device:usb-1-2-abd", "a"),
            ("family:nintendo", "nintendo"),
            ("family:xbox", "both"),
        ] {
            assert_eq!(
                b.assign("p1", "global", scope_id, id),
                Status::Invalid,
                "{id} in \"{scope_id}\""
            );
        }
        for scope_id in [
            "all",
            "family:",
            "family:sega",
            "device:",
            "device:USB",
            "game:x",
            "family:nintendo ",
        ] {
            assert_eq!(
                b.assign("p1", "global", scope_id, ""),
                Status::Invalid,
                "\"{scope_id}\" is no slot"
            );
        }
        assert_eq!(
            b.assign("p1", "global", &format!("device:{A}"), "both"),
            Status::Ok
        );
        assert_eq!(
            engine(&b, "nintendo", A),
            Engine::default(),
            "a device's profile with another family's match does not fit"
        );
        assert!(b
            .list("p1")
            .unwrap()
            .iter()
            .all(|s| s.id == "both" || !s.assigned));
    }

    #[test]
    fn a_save_that_changes_the_match_takes_the_profile_out_of_its_slot() {
        let mut b = book();
        b.save("p1", &swap_to("n", "west", r#"{"family":"nintendo"}"#));
        b.save("p1", &swap_to("every", "north", ""));
        assert_eq!(b.assign("p1", "global", "family:nintendo", "n"), Status::Ok);
        assert_eq!(b.assign("p1", "global", "", "every"), Status::Ok);
        let every = engine_of(&b, "every");
        // The same profile for PlayStation pads now: it leaves Nintendo's slot, takes no other.
        assert_eq!(
            b.save("p1", &swap_to("n", "west", r#"{"family":"playstation"}"#))
                .0,
            Status::Ok
        );
        assert_eq!(engine(&b, "nintendo", "x"), every);
        assert_eq!(engine(&b, "playstation", "x"), every, "not assigned");
        let n = b
            .list("p1")
            .unwrap()
            .into_iter()
            .find(|s| s.id == "n")
            .unwrap();
        assert_eq!((n.assigned, n.slot.as_str()), (false, "family:playstation"));
        // The file says so too.
        let copy = files(&b)
            .iter()
            .fold(MemStore::default(), |store, (name, text)| {
                store.with("p1", name, text)
            });
        let mut again = opened(copy);
        assert_eq!(engine(&again, "nintendo", "x"), every);
        assert!(again.take_journal().is_empty());
        // A save that keeps the match keeps the slot.
        assert_eq!(b.save("p1", &swap_to("every", "south", "")).0, Status::Ok);
        assert!(b
            .list("p1")
            .unwrap()
            .iter()
            .any(|s| s.id == "every" && s.assigned));
    }

    #[test]
    fn a_slot_file_with_bad_entries_keeps_the_good_ones() {
        let store = MemStore::default()
            .with(
                "p1",
                "n.json",
                &swap_to("n", "west", r#"{"family":"nintendo"}"#),
            )
            .with("p1", "plain.json", &profile("plain", ""))
            .with(
                "p1",
                ASSIGNMENTS,
                r#"{"global":{"family:nintendo":"n","all":"n","family:sega":"plain","device:x":"ghost","":"plain","family:xbox":7}}"#,
            );
        let mut b = opened(store);
        assert_eq!(engine(&b, "nintendo", "x"), engine_of(&b, "n"));
        assert_eq!(engine(&b, "xbox", "y"), Engine::default());
        let journal = b.take_journal().join("\n");
        for needle in [
            "\"n\" is not for the slot \"all\" of global",
            "the slot \"family:sega\" of global is no assignment",
            "the slot \"\" of global is no assignment",
            "the slot \"family:xbox\" of global is no assignment",
            "the profile \"ghost\" of the slot \"device:x\" of global does not exist",
        ] {
            assert!(journal.contains(needle), "{needle:?} not in {journal}");
        }
    }

    #[test]
    fn the_summary_tells_what_changed() {
        let mut b = book();
        b.save("p1", &profile("m", r#""inherits":"nintendo","mappings":[{"from":"west","to":{"type":"button","code":"south"}},{"from":"l1","to":{"type":"button","code":"l1"}}],"settings":{"right_stick":{"curve":"precise"}}"#));
        let s = b
            .list("p1")
            .unwrap()
            .into_iter()
            .find(|s| s.id == "m")
            .unwrap();
        assert_eq!(s.layout, "nintendo");
        assert_eq!(
            s.remapped, 1,
            "west differs from the layout; l1 to itself does not"
        );
        assert!(!s.left_stick_changed && s.right_stick_changed && s.changed);
        assert_eq!(s.inherits, "nintendo");
        b.save("p1", &profile("plain", ""));
        let s = b
            .list("p1")
            .unwrap()
            .into_iter()
            .find(|s| s.id == "plain")
            .unwrap();
        assert!(!s.changed && s.remapped == 0 && s.layout == "standard");
    }

    #[test]
    fn at_most_256_profiles_per_console_profile() {
        let mut b = book();
        for n in 0..MAX_PROFILES {
            assert_eq!(b.save("p1", &profile(&format!("p{n}"), "")).0, Status::Ok);
        }
        let (status, _, errors) = b.save("p1", &profile("one-more", ""));
        assert_eq!(status, Status::Full);
        assert!(errors[0].contains("at most 256"));
        assert_eq!(
            b.save("p1", &profile("p3", r#""description":"again""#)).0,
            Status::Ok,
            "replacing is fine"
        );
    }

    #[test]
    fn files_are_validated_on_load_and_bad_ones_are_not_used() {
        let store = [
            ("good.json", profile("good", r#""inherits":"nintendo""#)),
            ("bad.json", r#"{"schema_version":1,"id":"bad"}"#.to_owned()),
            ("other.json", profile("renamed", "")),
            ("nintendo.json", profile("nintendo", "")),
            ("kid.json", profile("kid", r#""inherits":"good""#)),
            ("huge.json", " ".repeat(profile::MAX_BYTES + 1)),
            (ASSIGNMENTS, r#"{"global":{"all":"good"}}"#.to_owned()),
        ]
        .iter()
        .fold(MemStore::default(), |store, (name, text)| {
            store.with("p1", name, text)
        });
        let mut b = opened(store);
        assert_eq!(ids(&mut b), ["default", "nintendo", "good"]);
        assert!(b
            .list("p1")
            .unwrap()
            .iter()
            .any(|s| s.id == "good" && s.assigned));
        let journal = b.take_journal().join("\n");
        for needle in [
            "bad.json refused: /: \"name\" is required",
            "other.json holds the id \"renamed\"",
            "nintendo.json claims a built-in profile",
            "kid.json refused: /inherits: no built-in profile \"good\"",
            "huge.json refused: /: 65537 bytes, larger than 65536",
        ] {
            assert!(journal.contains(needle), "{needle:?} not in {journal}");
        }
    }

    /// RUY-603: the settings document holds one entry per pad with a choice, written whole.
    #[test]
    fn the_confirm_buttons_are_written_per_pad() {
        let mut b = book();
        assert_eq!(b.confirm_button("p1", "pad-a"), Confirm::Family);
        assert_eq!(
            b.set_confirm_button("p1", "pad-a", Confirm::East),
            Status::Ok
        );
        assert_eq!(
            b.set_confirm_button("p1", "pad-b", Confirm::South),
            Status::Ok
        );
        assert_eq!(
            files(&b)[SETTINGS],
            r#"{"confirm_buttons":{"pad-a":"east","pad-b":"south"}}"#
        );
        assert_eq!(
            b.set_confirm_button("p1", "pad-a", Confirm::Family),
            Status::Ok
        );
        assert_eq!(
            files(&b)[SETTINGS],
            r#"{"confirm_buttons":{"pad-b":"south"}}"#,
            "family removes the entry"
        );
        assert_eq!(b.confirm_button("p1", "pad-b"), Confirm::South);
        assert_eq!(
            b.confirm_button("p2", "pad-b"),
            Confirm::Family,
            "per profile"
        );
    }

    #[test]
    fn a_failed_write_changes_nothing() {
        let store = MemStore::default();
        store.refuse_writes();
        let mut b = opened(store);
        assert_eq!(b.save("p1", &profile("x", "")).0, Status::Failed);
        assert_eq!(ids(&mut b), ["default", "nintendo"]);
        assert_eq!(b.assign("p1", "global", "", "nintendo"), Status::Failed);
        assert!(b.list("p1").unwrap().iter().all(|s| !s.assigned));
        assert!(b.take_journal()[0].contains("saving profile p1/x failed"));
    }

    #[test]
    fn the_directory_store_survives_a_restart() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("profiles");
        let mut b = opened(DirStore::new(root.clone()));
        assert_eq!(
            b.save("p1", &profile("mine", r#""inherits":"nintendo""#)).0,
            Status::Ok
        );
        assert_eq!(b.assign("p1", "global", "", "mine"), Status::Ok);
        assert!(root.join("p1").join("mine.json").is_file());
        assert!(!root.join("p1").join(".mine.json.tmp").exists());
        let mut again = opened(DirStore::new(root.clone()));
        let s = again.list("p1").unwrap();
        assert!(s
            .iter()
            .any(|s| s.id == "mine" && s.assigned && s.layout == "nintendo"));
        assert_eq!(again.delete("p1", "mine"), Status::Ok);
        assert!(!root.join("p1").join("mine.json").exists());
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = |p: &std::path::Path| fs::metadata(p).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode(&root.join("p1")), 0o700);
            assert_eq!(mode(&root.join("p1").join(ASSIGNMENTS)), 0o600);
        }
    }

    #[cfg(unix)]
    #[test]
    fn the_directory_store_never_follows_a_link() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("profiles");
        fs::create_dir_all(root.join("p1")).unwrap();
        let outside = dir.path().join("outside.json");
        fs::write(&outside, profile("linked", "")).unwrap();
        std::os::unix::fs::symlink(&outside, root.join("p1").join("linked.json")).unwrap();
        let mut b = opened(DirStore::new(root));
        assert_eq!(ids(&mut b), ["default", "nintendo"]);
    }

    #[test]
    fn a_directory_entry_that_cannot_be_read_fails_the_profile_files() {
        let dir = tempfile::tempdir().unwrap();
        fs::write(dir.path().join("a.json"), "one").unwrap();
        fs::write(dir.path().join("b.json"), "two").unwrap();
        // A real entry that cannot be typed is not fakeable, so the iteration error is: an `Err`
        // between two good entries, as `read_dir` yields when one entry cannot be read. Which profile
        // it was is not known, so its assignment would go with the next write.
        let mut entries: Vec<io::Result<fs::DirEntry>> =
            fs::read_dir(dir.path()).unwrap().collect();
        entries.insert(1, Err(io::Error::from(io::ErrorKind::PermissionDenied)));
        assert!(read_files(entries.into_iter()).is_err());
        let mut files = read_files(fs::read_dir(dir.path()).unwrap()).unwrap();
        files.sort();
        assert_eq!(
            files,
            [
                ("a.json".to_string(), "one".to_string()),
                ("b.json".to_string(), "two".to_string())
            ]
        );
    }

    // ---- controls for one game (RUY-2452) ------------------------------------------------------

    const EMU: &str = "org.example.Emu";
    const EMU_ITEM: &str = "flatpak:org.example.Emu";
    const ROM: &str = "rom:0123456789abcdef0123456789abcdef";
    const PAD: &str = "usb-1-2-abc";

    /// A profile of `item` with `extra` in it.
    fn for_item(id: &str, item: &str, extra: &str) -> String {
        profile(id, extra).replace(
            r#"{"type":"global"}"#,
            &format!(r#"{{"type":"game","game_id":"{item}"}}"#),
        )
    }

    fn to(from: &str, code: &str) -> String {
        format!(r#""mappings":[{{"from":"{from}","to":{{"type":"button","code":"{code}"}}}}]"#)
    }

    /// Saves `text` for p1 and assigns it.
    fn put(b: &mut Book, scope: &str, scope_id: &str, text: &str) {
        put_for(b, "p1", scope, scope_id, text);
    }

    fn put_for(b: &mut Book, console: &str, scope: &str, scope_id: &str, text: &str) {
        let (status, id, errors) = b.save(console, text);
        assert_eq!(status, Status::Ok, "{errors:?}");
        assert_eq!(b.assign(console, scope, scope_id, &id), Status::Ok);
    }

    fn chain_of(b: &Book, whose: Whose, item: &str, family: &str, device: &str) -> Vec<String> {
        let running = Running::of(EMU, item).unwrap();
        b.effective(whose, &running, family, device).unwrap().1
    }

    #[test]
    fn a_game_stands_on_its_app_which_stands_on_all_games() {
        let mut b = book();
        put(&mut b, "global", "", &profile("all", &to("l1", "l3")));
        put(
            &mut b,
            EMU_ITEM,
            "",
            &for_item("emu", EMU_ITEM, &to("r1", "r3")),
        );
        put(
            &mut b,
            ROM,
            "",
            &for_item("rom", ROM, &to("select", "start")),
        );
        let own = Whose::own("p1");
        assert_eq!(
            chain_of(&b, own, ROM, "xbox", PAD),
            ["rom", "emu", "all", "default"]
        );
        // Another game of the app, the app itself, another app.
        assert_eq!(
            chain_of(&b, own, "", "xbox", PAD),
            ["emu", "all", "default"]
        );
        assert_eq!(
            chain_of(&b, own, EMU_ITEM, "xbox", PAD),
            ["emu", "all", "default"]
        );
        let other = Running::of("org.example.Other", "").unwrap();
        assert_eq!(
            b.effective(own, &other, "xbox", PAD).unwrap().1,
            ["all", "default"]
        );
        // The engine and the document hold one change of each level.
        let running = Running::of(EMU, ROM).unwrap();
        let (json, _) = b.effective(own, &running, "xbox", PAD).unwrap();
        let document = profile::parse(&json).unwrap();
        assert_eq!(document.id, "rom");
        assert_eq!(document.inherits.as_deref(), Some("default"));
        let engine = b.engine_for(own, &running, "xbox", PAD);
        assert_eq!(engine.buttons_differing(&Engine::default()), 3);
        assert_eq!(Engine::compile(&Resolved::merge([&document])), engine);
    }

    #[test]
    fn a_narrower_slot_hides_the_wider_ones_of_its_level_only() {
        let mut b = book();
        put(&mut b, "global", "", &profile("all", &to("l1", "l3")));
        put(&mut b, ROM, "", &for_item("rom", ROM, &to("r1", "r3")));
        let family = for_item("rom-x", ROM, r#""match":{"family":"xbox"}"#);
        put(&mut b, ROM, "family:xbox", &family);
        let device = for_item("rom-d", ROM, &format!(r#""match":{{"device":"{PAD}"}}"#));
        put(&mut b, ROM, &format!("device:{PAD}"), &device);
        let own = Whose::own("p1");
        for (family, device, first) in [
            ("nintendo", "x", "rom"),
            ("xbox", "x", "rom-x"),
            ("xbox", PAD, "rom-d"),
        ] {
            assert_eq!(
                chain_of(&b, own, ROM, family, device),
                [first, "all", "default"]
            );
        }
    }

    /// A layout counts at its level, under that profile's own mappings; none keeps what lies below.
    #[test]
    fn a_games_layout_replaces_the_one_below_and_none_keeps_it() {
        let mut b = book();
        put(
            &mut b,
            "global",
            "",
            &profile("all", r#""inherits":"nintendo""#),
        );
        put(&mut b, ROM, "", &for_item("rom", ROM, &to("l1", "l3")));
        let own = Whose::own("p1");
        let running = Running::of(EMU, ROM).unwrap();
        let layout = |b: &Book| {
            let (json, chain) = b.effective(own, &running, "xbox", PAD).unwrap();
            let p = profile::parse(&json).unwrap();
            (chain, p.inherits.unwrap())
        };
        let kept = ["rom", "all", "nintendo", "default"].map(str::to_owned);
        assert_eq!(layout(&b), (kept.to_vec(), "nintendo".to_owned()));
        let standard = for_item("rom", ROM, r#""inherits":"default""#);
        assert_eq!(b.save("p1", &standard).0, Status::Ok);
        let replaced = ["rom", "default", "all", "nintendo", "default"].map(str::to_owned);
        assert_eq!(layout(&b), (replaced.to_vec(), "default".to_owned()));
        assert_eq!(
            b.engine_for(own, &running, "xbox", PAD),
            Engine::default(),
            "by position again, also over an all-games layout"
        );
    }

    #[test]
    fn a_guest_has_its_own_for_all_games_and_the_leads_for_the_game() {
        let mut b = book();
        put(&mut b, "global", "", &profile("lead-all", &to("l1", "l3")));
        put(
            &mut b,
            EMU_ITEM,
            "",
            &for_item("lead-emu", EMU_ITEM, &to("r1", "r3")),
        );
        let device = for_item("lead-pad", ROM, &format!(r#""match":{{"device":"{PAD}"}}"#));
        put(&mut b, ROM, &format!("device:{PAD}"), &device);
        put_for(
            &mut b,
            "p2",
            "global",
            "",
            &profile("own-all", &to("select", "start")),
        );
        put_for(
            &mut b,
            "p2",
            ROM,
            "",
            &for_item("own-rom", ROM, &to("start", "select")),
        );
        let guest = Whose {
            player: "p2",
            guest_of: Some("p1"),
        };
        assert_eq!(
            chain_of(&b, guest, ROM, "xbox", PAD),
            ["lead-emu", "own-all", "default"]
        );
        assert_eq!(
            chain_of(&b, Whose::own("p2"), ROM, "xbox", PAD),
            ["own-rom", "own-all", "default"],
            "a player has only its own"
        );
        let nobody = Whose {
            player: "p2",
            guest_of: Some(""),
        };
        assert_eq!(
            chain_of(&b, nobody, ROM, "xbox", PAD),
            ["own-all", "default"]
        );
    }

    #[test]
    fn a_profile_is_assigned_only_to_the_item_it_is_for() {
        let mut b = book();
        assert_eq!(b.save("p1", &for_item("rom", ROM, "")).0, Status::Ok);
        assert_eq!(b.save("p1", &profile("all", "")).0, Status::Ok);
        for (scope, id) in [
            ("global", "rom"),
            (EMU_ITEM, "rom"),
            (ROM, "all"),
            (ROM, "nintendo"),
            ("steam:70", ""),
            ("flatpak:com.valvesoftware.Steam", ""),
            ("flatpak:org.ruyaos.RomManager", ""),
            ("quake", ""),
            ("game", ""),
            ("", ""),
        ] {
            assert_eq!(
                b.assign("p1", scope, "", id),
                Status::Invalid,
                "{id} {scope}"
            );
        }
        assert_eq!(b.assign("p1", ROM, "family:xbox", "rom"), Status::Invalid);
        for item in ["steam:70", "flatpak:org.ruyaos.RomManager", "quake"] {
            let (status, _, errors) = b.save("p1", &for_item("x", item, ""));
            assert_eq!(status, Status::Invalid, "{item}");
            assert!(errors[0].starts_with("/scope/game_id: "), "{errors:?}");
        }
        // For another game now: it leaves the place it had.
        assert_eq!(b.assign("p1", ROM, "", "rom"), Status::Ok);
        assert_eq!(b.save("p1", &for_item("rom", EMU_ITEM, "")).0, Status::Ok);
        assert_eq!(files(&b)[ASSIGNMENTS], r#"{"global":{},"items":{}}"#);
    }

    #[test]
    fn the_items_are_in_the_file_and_bad_ones_are_named() {
        let mut b = book();
        put(&mut b, "global", "", &profile("all", ""));
        put(&mut b, ROM, "", &for_item("rom", ROM, ""));
        let text = format!(r#"{{"global":{{"all":"all"}},"items":{{"{ROM}":{{"all":"rom"}}}}}}"#);
        assert_eq!(files(&b)[ASSIGNMENTS], text);
        let bad = format!(
            r#"{{"items":{{"{ROM}":{{"all":"rom","x":"rom"}},"quake":{{"all":"rom"}},"{EMU_ITEM}":{{"all":"rom"}}}}}}"#
        );
        let store = MemStore::default()
            .with("p1", "rom.json", &for_item("rom", ROM, ""))
            .with("p1", ASSIGNMENTS, &bad);
        let mut b = opened(store);
        assert_eq!(
            chain_of(&b, Whose::own("p1"), ROM, "xbox", PAD),
            ["rom", "default"]
        );
        let journal = b.take_journal().join("\n");
        for needle in [
            format!("the slot \"x\" of {ROM} is no assignment"),
            "the slot \"all\" of quake is no assignment".to_owned(),
            format!("\"rom\" is not for the slot \"all\" of {EMU_ITEM}"),
        ] {
            assert!(journal.contains(&needle), "{needle:?} not in {journal}");
        }
        for garbled in [
            r#"{"items":[]}"#,
            r#"{"items":{"x":1}}"#,
            r#"{"global":7}"#,
            "[]",
        ] {
            assert!(levels_of(garbled).is_err(), "{garbled}");
        }
    }

    /// The most a console profile can hold, with the longest ids, is written and read back.
    #[test]
    fn every_assignment_at_the_limit_survives_a_restart() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("profiles");
        let mut b = opened(DirStore::new(root.clone()));
        let item = |n: usize| {
            let id = format!("org.example.g{n:03}{}", "x".repeat(200));
            format!("flatpak:{}", &id[..ruya_flatpak::MAX_SESSION_APP_ID])
        };
        let device = "d".repeat(64);
        let slot = format!("device:{device}");
        for n in 0..MAX_PROFILES {
            let id = format!("{n:03}{}", "p".repeat(61));
            let extra = format!(r#""match":{{"device":"{device}"}}"#);
            put(&mut b, &item(n), &slot, &for_item(&id, &item(n), &extra));
        }
        let start = std::time::Instant::now();
        let again = opened(DirStore::new(root.clone()));
        let took = start.elapsed();
        let list = again.list("p1").unwrap();
        assert_eq!(list.iter().filter(|s| s.assigned).count(), MAX_PROFILES);
        let size = fs::metadata(root.join("p1").join(ASSIGNMENTS)).unwrap();
        assert!(size.len() < MAX_CONTROL_BYTES as u64, "{}", size.len());
        println!("{} bytes of assignments, all read in {took:?}", size.len());
    }

    #[test]
    fn assignments_too_large_to_read_back_are_not_written() {
        let mut b = book();
        put(&mut b, ROM, "", &for_item("rom", ROM, ""));
        let (before, kept) = (files(&b), b.shelf("p1").assigned.clone());
        let mut huge = kept.clone();
        for n in 0..5000 {
            let item = Level::Item(format!("rom:{n:032x}"));
            huge.insert((item, Slot::All), "p".repeat(64));
        }
        assert_eq!(b.write_assignments("p1", huge), Status::Full);
        assert_eq!(files(&b), before);
        assert_eq!(b.shelf("p1").assigned, kept);
    }

    #[test]
    fn forgetting_an_item_takes_its_profiles_of_every_slot() {
        let mut b = book();
        put(&mut b, ROM, "", &for_item("rom", ROM, ""));
        let family = for_item("rom-x", ROM, r#""match":{"family":"xbox"}"#);
        put(&mut b, ROM, "family:xbox", &family);
        assert_eq!(b.save("p1", &for_item("spare", ROM, "")).0, Status::Ok);
        put(&mut b, EMU_ITEM, "", &for_item("emu", EMU_ITEM, ""));
        put(&mut b, "global", "", &profile("all", ""));
        assert_eq!(b.forget_item("p1", ROM), Status::Ok);
        assert_eq!(ids(&mut b), ["default", "nintendo", "all", "emu"]);
        assert!(!files(&b)[ASSIGNMENTS].contains(ROM));
        assert_eq!(
            b.list("p1").unwrap().iter().filter(|s| s.assigned).count(),
            2
        );
        assert_eq!(b.forget_item("p1", ROM), Status::Ok, "nothing left");
    }

    /// The assignments go first: when they cannot be written, every file is still there.
    #[test]
    fn a_failed_forget_of_an_item_leaves_its_files() {
        let store = Arc::new(MemStore::default());
        let mut b = Book::new(store.clone());
        b.read_now("p1");
        put(&mut b, ROM, "", &for_item("rom", ROM, ""));
        let before = files(&b);
        store.refuse_writes();
        assert_eq!(b.forget_item("p1", ROM), Status::Failed);
        assert_eq!(files(&b), before);
        assert!(b
            .list("p1")
            .unwrap()
            .iter()
            .any(|s| s.id == "rom" && s.assigned));
    }

    #[test]
    fn a_games_summary_says_what_it_holds() {
        let mut b = book();
        let mut summary = |extra: &str| {
            assert_eq!(b.save("p1", &for_item("g", ROM, extra)).0, Status::Ok);
            let mut list = b.list("p1").unwrap();
            list.retain(|s| s.id == "g");
            let s = list.remove(0);
            assert_eq!((s.scope.as_str(), s.scope_id.as_str()), ("game", ROM));
            (s.layout, s.remapped, s.changed)
        };
        assert_eq!(summary(""), (String::new(), 0, false));
        // A value equal to what lies below is one the player set for this game.
        assert_eq!(summary(&to("l1", "l1")), (String::new(), 1, true));
        let standard = ("standard".to_owned(), 0, true);
        assert_eq!(summary(r#""inherits":"default""#), standard);
        let nintendo = ("nintendo".to_owned(), 0, true);
        assert_eq!(summary(r#""inherits":"nintendo""#), nintendo);
        let stick = r#""settings":{"left_stick":{"inner_deadzone":0.08}}"#;
        assert_eq!(summary(stick), (String::new(), 0, true));
        let empty = r#""settings":{"left_stick":{}}"#;
        assert_eq!(summary(empty), (String::new(), 0, false));
    }

    // ---- forgetting a console profile (RUY-468) -----------------------------------------------

    /// A directory store under a temp dir with p1 and p2 saved (p1 read once, so its shelf is
    /// cached) and a file next to the root that no forget may touch.
    fn forget_fixture() -> (tempfile::TempDir, PathBuf, Book) {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("profiles");
        fs::write(dir.path().join("outside.txt"), "keep").unwrap();
        let mut b = opened(DirStore::new(root.clone()));
        assert_eq!(b.save("p1", &profile("mine", "")).0, Status::Ok);
        assert_eq!(b.assign("p1", "global", "", "nintendo"), Status::Ok);
        assert_eq!(b.save("p2", &profile("theirs", "")).0, Status::Ok);
        assert_eq!(ids(&mut b), ["default", "nintendo", "mine"]);
        (dir, root, b)
    }

    #[test]
    fn forget_removes_the_console_directory_and_what_was_read_of_it() {
        let (dir, root, mut b) = forget_fixture();
        assert_eq!(b.forget("p1"), Status::Ok);
        assert!(
            fs::symlink_metadata(root.join("p1")).is_err(),
            "the directory and its files are gone"
        );
        assert_eq!(
            ids(&mut b),
            ["default", "nintendo"],
            "the cached shelf is gone: the next list reads the empty store"
        );
        assert!(b.list("p1").unwrap().iter().all(|s| !s.assigned));
        assert!(root.join("p2").join("theirs.json").is_file(), "p2 is kept");
        assert!(dir.path().join("outside.txt").is_file());
        // The list read p1 again: nothing was written, the directory is still not there.
        assert!(fs::symlink_metadata(root.join("p1")).is_err());
        assert_eq!(b.forget("p1"), Status::Ok, "a second forget is ok");
        assert_eq!(b.forget("p9"), Status::Ok, "a missing directory is ok");
        let mut empty = opened(DirStore::new(dir.path().join("no-root")));
        assert_eq!(empty.forget("p1"), Status::Ok, "no root at all is ok");
        assert_eq!(empty.stored_consoles(), Ok(vec![]));
    }

    #[test]
    fn forget_drops_the_cached_shelf() {
        let mut b = book();
        assert_eq!(b.save("p1", &profile("mine", "")).0, Status::Ok);
        assert_eq!(ids(&mut b), ["default", "nintendo", "mine"]);
        assert_eq!(b.forget("p1"), Status::Ok);
        assert_eq!(ids(&mut b), ["default", "nintendo"]);
        // A store that fails still loses the shelf (part of the directory may be gone) and says so.
        let mut failing = opened(MemStore::default());
        assert_eq!(failing.save("p1", &profile("mine", "")).0, Status::Ok);
        assert_eq!(ids(&mut failing), ["default", "nintendo", "mine"]);
        let refusing = MemStore::default();
        refusing.refuse_writes();
        failing.store = Arc::new(refusing);
        assert_eq!(failing.forget("p1"), Status::Failed);
        assert_eq!(ids(&mut failing), ["default", "nintendo"]);
        assert!(failing.take_journal()[0].contains("removing the controller profiles of p1"));
    }

    #[test]
    fn a_forget_repeated_after_a_failed_flush_flushes_again() {
        let (_dir, root, mut b) = forget_fixture();
        let flushes: Arc<Mutex<Vec<PathBuf>>> = Arc::default();
        let seen = flushes.clone();
        let mut store = DirStore::new(root.clone());
        store.flush = Box::new(move |path| {
            seen.lock().unwrap().push(path.to_owned());
            Err(io::Error::other("no"))
        });
        b.store = Arc::new(store);
        assert_eq!(b.forget("p1"), Status::Failed);
        assert!(fs::symlink_metadata(root.join("p1")).is_err(), "gone");
        assert_eq!(b.forget("p1"), Status::Failed, "still not on disk");
        assert_eq!(*flushes.lock().unwrap(), [root.clone(), root]);
    }

    /// A store whose directory cannot be read.
    struct Unreadable;

    impl ProfileStore for Unreadable {
        fn read_all(&self, _console: &str) -> io::Result<Files> {
            Err(io::Error::other("the directory is unreadable"))
        }
        fn write(&self, _: &str, _: &str, _: &str) -> io::Result<()> {
            Err(io::Error::other("unreadable"))
        }
        fn remove(&self, _: &str, _: &str) -> io::Result<()> {
            Err(io::Error::other("unreadable"))
        }
        fn sync(&self, _: &str) -> io::Result<()> {
            Err(io::Error::other("unreadable"))
        }
        fn remove_all(&self, _: &str) -> io::Result<()> {
            Err(io::Error::other("unreadable"))
        }
        fn set_aside(&self, _: &str, _: &str) -> io::Result<String> {
            Err(io::Error::other("unreadable"))
        }
        fn list_consoles(&self) -> io::Result<Vec<String>> {
            Err(io::Error::other("unreadable"))
        }
    }

    #[test]
    fn an_unreadable_directory_is_journaled_once_per_failure_streak() {
        let mut b = Book::new(Arc::new(Unreadable));
        for _ in 0..1000 {
            b.read_now("p1");
        }
        let journal = b.take_journal();
        assert_eq!(journal.len(), 1, "{journal:?}");
        assert!(journal[0].contains("reading the profiles of p1 failed"));
        // No call reads by itself or journals: they answer `failed`, a pad has the defaults.
        assert_eq!(b.confirm_button("p1", "pad"), Confirm::Family);
        assert_eq!(engine(&b, "xbox", "pad"), Engine::default());
        assert_eq!(b.confirm_buttons("p1"), Err(Status::Failed));
        assert_eq!(
            b.set_confirm_button("p1", "pad", Confirm::East),
            Status::Failed
        );
        assert_eq!(b.list("p1"), Err(Status::Failed));
        assert_eq!(b.save("p1", &profile("x", "")).0, Status::Failed);
        assert_eq!(b.assign("p1", "global", "", "nintendo"), Status::Failed);
        assert_eq!(b.delete("p1", "x"), Status::Failed);
        assert!(b.take_journal().is_empty(), "the streak is journaled");
        // The streak is per console: a second console journals its own line, once.
        for _ in 0..10 {
            b.read_now("p2");
        }
        let journal = b.take_journal();
        assert_eq!(journal.len(), 1, "{journal:?}");
        assert!(journal[0].contains("profiles of p2 failed"));
    }

    #[test]
    fn a_directory_that_becomes_readable_loads_and_a_new_failure_journals_again() {
        let mut b = Book::new(Arc::new(Unreadable));
        b.read_now("p1");
        assert_eq!(b.take_journal().len(), 1);
        // The directory comes back: the next read brings it, with no stale failure.
        b.store = Arc::new(MemStore::default().with(
            "p1",
            SETTINGS,
            r#"{"confirm_buttons":{"pad":"east"}}"#,
        ));
        b.read_now("p1");
        assert_eq!(b.confirm_button("p1", "pad"), Confirm::East);
        assert!(b.take_journal().is_empty());
        // It fails again later (the shelf is dropped, as a hand-removed directory would be): a new
        // streak, journaled once.
        b.shelves.remove("p1");
        b.store = Arc::new(Unreadable);
        for _ in 0..5 {
            b.read_now("p1");
        }
        assert_eq!(b.confirm_button("p1", "pad"), Confirm::Family);
        let journal = b.take_journal();
        assert_eq!(journal.len(), 1, "{journal:?}");
        assert!(journal[0].contains("reading the profiles of p1 failed"));
    }

    // ---- the read (RUY-2480) -------------------------------------------------------------------

    #[test]
    fn one_read_at_a_time_per_console_profile() {
        let mut b = Book::default();
        assert!(b.begin_read("p1"));
        assert!(!b.begin_read("p1"), "under way");
        assert!(b.begin_read("p2"), "another's is its own");
        let empty = || read(&MemStore::default(), "p1");
        assert!(b.end_read("p1", empty()));
        assert!(!b.begin_read("p1"), "read once");
        // One that failed is asked for again.
        assert!(!b.end_read("p2", Loaded::failed(io::Error::other("no"))));
        assert!(b.begin_read("p2"));
    }

    /// A control file that is there and cannot be read whole fails the read: an assignment after it
    /// would replace a file nobody has seen.
    #[test]
    fn a_control_file_that_cannot_be_read_fails_the_read_and_stays() {
        for name in [ASSIGNMENTS, SETTINGS] {
            let dir = tempfile::tempdir().unwrap();
            let p1 = dir.path().join("p1");
            fs::create_dir_all(&p1).unwrap();
            let large = " ".repeat(MAX_CONTROL_BYTES + 1);
            fs::write(p1.join(name), &large).unwrap();
            let mut b = opened(DirStore::new(dir.path().to_owned()));
            assert!(!b.is_read("p1") && b.is_read("p2"));
            assert_eq!(b.assign("p1", "global", "", "nintendo"), Status::Failed);
            assert_eq!(
                b.set_confirm_button("p1", "pad", Confirm::East),
                Status::Failed
            );
            assert_eq!(fs::read_to_string(p1.join(name)).unwrap(), large);
            let journal = b.take_journal();
            assert_eq!(journal.len(), 1, "{journal:?}");
            let why = format!("reading the profiles of p1 failed: {name}: larger than");
            assert!(journal[0].contains(&why), "{journal:?}");
        }
    }

    /// Makes a file one that is there and cannot be read, until the answer is dropped.
    struct Shut {
        #[cfg(windows)]
        _held: fs::File,
        #[cfg(unix)]
        path: PathBuf,
    }

    impl Shut {
        #[cfg(windows)]
        fn new(path: &Path) -> Shut {
            use std::os::windows::fs::OpenOptionsExt;
            let mut alone = fs::OpenOptions::new();
            let _held = alone.read(true).share_mode(0).open(path).unwrap();
            Shut { _held }
        }

        #[cfg(unix)]
        fn new(path: &Path) -> Shut {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(path, fs::Permissions::from_mode(0o000)).unwrap();
            let path = path.to_owned();
            Shut { path }
        }
    }

    #[cfg(unix)]
    impl Drop for Shut {
        fn drop(&mut self) {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&self.path, fs::Permissions::from_mode(0o600));
        }
    }

    /// A read error of any file, a profile's too, keeps every choice: nothing is known in part, so
    /// nothing is written over, and all is there once the file can be read again.
    #[test]
    fn a_file_that_cannot_be_read_for_now_loses_no_choice() {
        for name in [ASSIGNMENTS, SETTINGS, "mine.json"] {
            let dir = tempfile::tempdir().unwrap();
            let store = || DirStore::new(dir.path().to_owned());
            let mut b = opened(store());
            let mine = swap_to("mine", "west", "");
            assert_eq!(b.save("p1", &mine).0, Status::Ok);
            assert_eq!(b.assign("p1", "global", "", "mine"), Status::Ok);
            assert_eq!(b.set_confirm_button("p1", "pad", Confirm::East), Status::Ok);
            let before = files(&b);
            let its_engine = engine_of(&b, "mine");

            let path = dir.path().join("p1").join(name);
            let shut = Shut::new(&path);
            if fs::File::open(&path).is_ok() {
                return; // root opens everything
            }
            let mut b = opened(store());
            let journal = b.take_journal();
            assert_eq!(journal.len(), 1, "{journal:?}");
            assert!(
                journal[0].contains(&format!("profiles of p1 failed: {name}: ")),
                "{journal:?}"
            );
            assert_eq!(engine(&b, "xbox", "pad"), Engine::default());
            assert_eq!(b.assign("p1", "global", "", "nintendo"), Status::Failed);
            assert_eq!(b.save("p1", &mine).0, Status::Failed);
            drop(shut);

            assert_eq!(files(&b), before, "{name}");
            b.read_now("p1");
            assert_eq!(engine(&b, "xbox", "pad"), its_engine);
            assert_eq!(b.confirm_button("p1", "pad"), Confirm::East);
        }
    }

    #[test]
    fn a_garbled_control_file_is_kept_aside_and_the_profile_starts_without_it() {
        for (name, text) in [
            (ASSIGNMENTS, &br#"{"global":{"all":"nin"#[..]),
            (ASSIGNMENTS, br#"{"global":"nintendo"}"#),
            (ASSIGNMENTS, b"\xff\xfe"),
            (SETTINGS, b""),
            (SETTINGS, br#"{"confirm_buttons":"east"}"#),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let p1 = dir.path().join("p1");
            fs::create_dir_all(&p1).unwrap();
            fs::write(p1.join(name), text).unwrap();
            let mut b = opened(DirStore::new(dir.path().to_owned()));
            let aside = || {
                let mut found = fs::read_dir(&p1).unwrap().filter_map(|e| {
                    let e = e.unwrap();
                    let of = format!("{name}{}", ruya_fs::ASIDE);
                    let found = e.file_name().to_string_lossy().starts_with(&of);
                    found.then(|| e.path())
                });
                (found.next().expect("kept"), found.next())
            };
            let (kept, none) = aside();
            assert_eq!((fs::read(&kept).unwrap().as_slice(), none), (text, None));
            assert!(!p1.join(name).exists());
            let journal = b.take_journal();
            assert_eq!(journal.len(), 1, "{journal:?}");
            let where_to = kept.file_name().unwrap().to_string_lossy().into_owned();
            assert!(journal[0].contains(&where_to), "{journal:?}");
            // A clean start: the choices are made anew, and the copy stays.
            assert_eq!(b.assign("p1", "global", "", "nintendo"), Status::Ok);
            assert_eq!(b.set_confirm_button("p1", "pad", Confirm::East), Status::Ok);
            assert_eq!(fs::read(&kept).unwrap(), text);
            let mut again = opened(DirStore::new(dir.path().to_owned()));
            assert!(again.take_journal().is_empty(), "said once");
            assert_eq!(again.confirm_button("p1", "pad"), Confirm::East);
        }
    }

    #[test]
    fn a_garbled_control_file_that_cannot_be_set_aside_fails_the_read() {
        let store = MemStore::default().with("p1", ASSIGNMENTS, "garbled");
        store.refuse_writes();
        let mut b = opened(store);
        assert!(!b.is_read("p1"));
        assert_eq!(files(&b)[ASSIGNMENTS], "garbled");
        assert!(b.take_journal()[0].contains("is not an assignment file, setting it aside"));
    }

    /// Makes a file one that can be read but not moved, until the answer is dropped.
    #[cfg(windows)]
    fn pinned(path: &Path) -> fs::File {
        use std::os::windows::fs::OpenOptionsExt;
        const FILE_SHARE_READ: u32 = 1;
        let mut open = fs::OpenOptions::new();
        let open = open.read(true).share_mode(FILE_SHARE_READ);
        open.open(path).unwrap()
    }

    /// The folder is what a rename writes.
    #[cfg(unix)]
    fn pinned(path: &Path) -> impl Drop {
        use std::os::unix::fs::PermissionsExt;
        struct Folder(PathBuf);
        impl Drop for Folder {
            fn drop(&mut self) {
                let _ = fs::set_permissions(&self.0, fs::Permissions::from_mode(0o700));
            }
        }
        let folder = path.parent().unwrap().to_owned();
        fs::set_permissions(&folder, fs::Permissions::from_mode(0o500)).unwrap();
        Folder(folder)
    }

    /// The rename itself fails: the garbled file stays as it is, nothing is written over it, and the
    /// next read sets it aside.
    #[test]
    fn a_control_file_whose_rename_fails_stays_until_it_works() {
        let dir = tempfile::tempdir().unwrap();
        let p1 = dir.path().join("p1");
        fs::create_dir_all(&p1).unwrap();
        let path = p1.join(ASSIGNMENTS);
        fs::write(&path, "garbled").unwrap();
        let hold = pinned(&path);
        #[cfg(unix)]
        if fs::write(p1.join("probe"), "").is_ok() {
            return; // root writes everywhere
        }
        let mut b = opened(DirStore::new(dir.path().to_owned()));
        assert!(!b.is_read("p1"));
        let journal = b.take_journal();
        assert!(journal[0].contains("setting it aside: "), "{journal:?}");
        assert_eq!(b.assign("p1", "global", "", "nintendo"), Status::Failed);
        assert_eq!(fs::read_to_string(&path).unwrap(), "garbled");
        drop(hold);
        b.read_now("p1");
        assert!(b.is_read("p1") && !path.exists());
        assert!(b.take_journal()[0].contains("kept as _assignments.json.corrupt-"));
    }

    /// A store that sets one file aside and then no other.
    struct OneAside(MemStore);

    impl ProfileStore for OneAside {
        fn read_all(&self, console: &str) -> io::Result<Files> {
            self.0.read_all(console)
        }
        fn write(&self, console: &str, name: &str, text: &str) -> io::Result<()> {
            self.0.write(console, name, text)
        }
        fn remove(&self, console: &str, name: &str) -> io::Result<()> {
            self.0.remove(console, name)
        }
        fn sync(&self, console: &str) -> io::Result<()> {
            self.0.sync(console)
        }
        fn remove_all(&self, console: &str) -> io::Result<()> {
            self.0.remove_all(console)
        }
        fn set_aside(&self, console: &str, name: &str) -> io::Result<String> {
            let kept = self.0.set_aside(console, name);
            self.0.refuse_writes();
            kept
        }
        fn list_consoles(&self) -> io::Result<Vec<String>> {
            self.0.list_consoles()
        }
    }

    #[test]
    fn a_read_that_fails_after_the_first_copy_still_names_it() {
        let store =
            MemStore::default()
                .with("p1", SETTINGS, "garbled")
                .with("p1", ASSIGNMENTS, "garbled");
        let mut b = opened(OneAside(store));
        assert!(!b.is_read("p1"));
        let journal = b.take_journal();
        assert_eq!(journal.len(), 2, "{journal:?}");
        assert!(journal[0].contains("_settings.json is not a settings file: kept as "));
        assert!(journal[1].contains("reading the profiles of p1 failed: _assignments.json"));
    }

    /// The copies and temporary files beside the profiles take no profile's place.
    #[test]
    fn only_profile_files_count_and_too_many_fail_the_read() {
        let dir = tempfile::tempdir().unwrap();
        let p1 = dir.path().join("p1");
        fs::create_dir_all(&p1).unwrap();
        for n in 0..MAX_PROFILE_FILES {
            fs::write(p1.join(format!("a{n}.json")), "").unwrap();
        }
        for name in [ASSIGNMENTS, SETTINGS] {
            fs::write(p1.join(name), "{}").unwrap();
            fs::write(p1.join(format!("{name}{}1", ruya_fs::ASIDE)), "").unwrap();
            fs::write(p1.join(format!(".{name}.tmp")), "").unwrap();
        }
        let store = DirStore::new(dir.path().to_owned());
        let files = store.read_all("p1").unwrap();
        assert_eq!(files.profiles.len(), MAX_PROFILE_FILES);
        assert!(files.assignments.is_some() && files.settings.is_some());
        fs::write(p1.join("one-more.json"), "").unwrap();
        let why = store.read_all("p1").unwrap_err().to_string();
        assert_eq!(why, "more than 512 profile files");
    }

    #[test]
    fn forget_refuses_a_hostile_id_and_touches_nothing() {
        let (dir, root, mut b) = forget_fixture();
        let long = "a".repeat(33);
        for id in [
            "",
            "..",
            "../etc",
            "a/b",
            ".",
            long.as_str(),
            "p3\n",
            "p1/..",
        ] {
            assert_eq!(b.forget(id), Status::Invalid, "{id:?}");
        }
        assert!(root.join("p1").join("mine.json").is_file());
        assert!(root.join("p1").join(ASSIGNMENTS).is_file());
        assert!(root.join("p2").join("theirs.json").is_file());
        assert!(dir.path().join("outside.txt").is_file());
        assert_eq!(
            ids(&mut b),
            ["default", "nintendo", "mine"],
            "the shelf is kept"
        );
        assert_eq!(
            b.forget(&"a".repeat(32)),
            Status::Ok,
            "32 characters is an id"
        );
    }

    #[test]
    fn stored_consoles_lists_directories_with_profile_ids_only() {
        let (_dir, root, mut b) = forget_fixture();
        fs::create_dir_all(root.join("bad name")).unwrap();
        fs::create_dir_all(root.join(".hidden")).unwrap();
        fs::write(root.join("p3"), "a file, not a directory").unwrap();
        assert_eq!(
            b.stored_consoles(),
            Ok(vec!["p1".to_owned(), "p2".to_owned()])
        );
        for n in 0..300 {
            fs::create_dir_all(root.join(format!("g{n:03}"))).unwrap();
        }
        let capped = b.stored_consoles().unwrap();
        assert_eq!(capped.len(), MAX_CONSOLES);
        // The first 256 by name, whatever the directory's order.
        assert_eq!((capped[0].as_str(), capped[255].as_str()), ("g000", "g255"));
        let mut mem = book();
        assert_eq!(mem.save("p1", &profile("mine", "")).0, Status::Ok);
        assert_eq!(mem.stored_consoles(), Ok(vec!["p1".to_owned()]));
        assert_eq!(mem.forget("p1"), Status::Ok);
        assert_eq!(mem.stored_consoles(), Ok(vec![]));
    }

    #[cfg(unix)]
    #[test]
    fn forget_unlinks_a_linked_console_directory_and_keeps_its_target() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("profiles");
        fs::create_dir_all(&root).unwrap();
        let target = dir.path().join("elsewhere");
        fs::create_dir_all(&target).unwrap();
        fs::write(target.join("mine.json"), profile("mine", "")).unwrap();
        std::os::unix::fs::symlink(&target, root.join("p1")).unwrap();
        let mut b = opened(DirStore::new(root.clone()));
        assert_eq!(b.stored_consoles(), Ok(vec!["p1".to_owned()]));
        assert_eq!(b.forget("p1"), Status::Ok);
        assert!(
            fs::symlink_metadata(root.join("p1")).is_err(),
            "the link is gone"
        );
        assert!(
            target.join("mine.json").is_file(),
            "its target is untouched"
        );
    }

    #[cfg(unix)]
    #[test]
    fn forget_unlinks_a_link_inside_and_keeps_its_target() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("profiles");
        fs::create_dir_all(root.join("p1")).unwrap();
        fs::write(root.join("p1").join("mine.json"), profile("mine", "")).unwrap();
        let outside = dir.path().join("outside.json");
        fs::write(&outside, profile("linked", "")).unwrap();
        let outside_dir = dir.path().join("outside-dir");
        fs::create_dir_all(&outside_dir).unwrap();
        fs::write(outside_dir.join("keep.json"), "keep").unwrap();
        std::os::unix::fs::symlink(&outside, root.join("p1").join("linked.json")).unwrap();
        std::os::unix::fs::symlink(&outside_dir, root.join("p1").join("dir-link")).unwrap();
        let mut b = opened(DirStore::new(root.clone()));
        assert_eq!(b.forget("p1"), Status::Ok);
        assert!(fs::symlink_metadata(root.join("p1")).is_err());
        assert_eq!(fs::read_to_string(&outside).unwrap(), profile("linked", ""));
        assert!(outside_dir.join("keep.json").is_file());
    }
}
