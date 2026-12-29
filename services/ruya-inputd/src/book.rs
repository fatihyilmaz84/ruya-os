//! Controller profiles per console profile (06-input.md §7): the built-in profiles, the stored
//! ones, the global assignment, inheritance and what applies to a pad. Pure: files go through
//! `ProfileStore` (`DirStore` on the console, `MemStore` in tests and development).
//!
//! Rules:
//! - A console profile's files are read once, by `read`, away from the `Book` (06 §7.1): the caller
//!   asks `begin_read`, reads without holding the book, and hands the result to `end_read`. Until
//!   then its pads have the defaults and the calls about its profiles answer `failed`. One read at a
//!   time per console profile; `forget` drops what a read under way brings.
//! - A read is whole or none: a file that is there and cannot be read fails it. A book that knew only
//!   a part would write that part back (an assignment whose profile it does not know goes).
//! - A control file (`ASSIGNMENTS`, `SETTINGS`) that is no such document is set aside, never written
//!   over; the console profile starts without it.
//! - Built-in: `default` (every input to itself, the default stick settings of 06 §7) and
//!   `nintendo` (the Nintendo button layout for games: south <-> east, west <-> north). They cannot
//!   be saved over, deleted or stored.
//! - A profile without `inherits` inherits from `default`. A chain walks at most 8 `inherits`
//!   links (the one to `default` counts) and never loops; a save that would break either for the
//!   profile or for one that inherits from it is refused (`not-allowed`), a parent that does not
//!   exist too (`invalid`).
//! - At most 64 stored profiles per console profile.
//! - Every file is validated when it is loaded; a file that fails (or whose name is not its id)
//!   is left on disk, reported in the journal and not used.
//! - Deleting a profile re-parents its children to its own parent; they keep their overrides. A
//!   global assignment that named it is removed.
//! - Global assignments (RUY-545): one per slot, all controllers, a family or one device
//!   (`Slot`); each names a built-in or a global profile whose `match` names that slot. A pad takes
//!   its device's slot, else its family's, else all controllers', else `default`. Assigning or
//!   emptying a slot never touches another; a save that changes an assigned profile's `match`
//!   takes it out of its old slot. Platform and game assignments are RUY-43.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use crate::engine::{Engine, Resolved, StickSettings};
use crate::mapping::Confirm;
use crate::profile::{self, Input, Mapping, Profile, Scope, Target};
use crate::routing::Status;
use ruya_ids::valid_profile_id;

pub const DEFAULT_ID: &str = "default";
pub const NINTENDO_ID: &str = "nintendo";
/// The most `inherits` links a chain may walk (06 §7).
pub const MAX_LEVELS: usize = 8;
/// The most stored profiles of one console profile.
pub const MAX_PROFILES: usize = 64;
/// The file of the assignments; not a profile id (ids start with a letter or digit).
pub const ASSIGNMENTS: &str = "_assignments.json";
/// The file of the console profile's own input settings (the Confirm button, 06 section 11.2);
/// not a profile id either.
pub const SETTINGS: &str = "_settings.json";
/// How many directory entries a read looks at for profiles; the control files do not count, they
/// are read by name.
const MAX_PROFILE_ENTRIES: usize = 256;
/// The largest control file that is read: a larger one fails the read, never a part of it.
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

/// The files of the console profiles' directories. Shared: a read runs on its own thread while the
/// book writes another console profile's files.
pub trait ProfileStore: Send + Sync {
    /// Every regular file. A missing directory has none; a file that cannot be read is an error.
    fn read_all(&self, console: &str) -> io::Result<Files>;
    /// Keeps a garbled file under another name, which it answers.
    fn set_aside(&self, console: &str, name: &str) -> io::Result<String>;
    /// Writes a file whole (a crash leaves the old one or the new one).
    fn write(&self, console: &str, name: &str, text: &str) -> io::Result<()>;
    /// Removes a file; a file that is not there is no error.
    fn remove(&self, console: &str, name: &str) -> io::Result<()>;
    /// Removes the console profile's directory and everything in it (RUY-468); a directory that
    /// is not there is no error. On an error, part of it may be left (the next sweep tries again).
    fn remove_all(&self, console: &str) -> io::Result<()>;
    /// The console profiles that have a directory: names that are valid profile ids, sorted, at
    /// most `MAX_CONSOLES`.
    fn list_consoles(&self) -> io::Result<Vec<String>>;
}

/// `<root>/<console profile>/<file>`: the service's StateDirectory (`/var/lib/ruya-input/profiles`),
/// directories 0700, files 0600, written under a temporary name and renamed.
pub struct DirStore {
    root: PathBuf,
}

impl DirStore {
    pub fn new(root: PathBuf) -> Self {
        DirStore { root }
    }

    fn make_dir(path: &Path) -> io::Result<()> {
        let mut b = fs::DirBuilder::new();
        b.recursive(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            b.mode(0o700);
        }
        b.create(path)
    }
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
/// (name, text). One that is gone meanwhile is none; one that cannot be read, or an entry that
/// cannot, fails them all: which profile is missing would not be known. Text that is no UTF-8 is an
/// empty one, which the loader reports.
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
            Ok(entries) => read_files(entries.take(MAX_PROFILE_ENTRIES))?,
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
        Self::make_dir(&self.root)?;
        let dir = self.root.join(console);
        Self::make_dir(&dir)?;
        let tmp = dir.join(format!(".{name}.tmp"));
        let _ = fs::remove_file(&tmp);
        let result = (|| {
            let mut options = fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            let mut file = options.open(&tmp)?;
            file.write_all(text.as_bytes())?;
            file.sync_all()?;
            fs::rename(&tmp, dir.join(name))
        })();
        if result.is_err() {
            let _ = fs::remove_file(&tmp);
        }
        result
    }

    fn remove(&self, console: &str, name: &str) -> io::Result<()> {
        match fs::remove_file(self.root.join(console).join(name)) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
            other => other,
        }
    }

    fn remove_all(&self, console: &str) -> io::Result<()> {
        let dir = self.root.join(console);
        // Never follow a link: the console directory is looked at, not through.
        let meta = match fs::symlink_metadata(&dir) {
            Ok(m) => m,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(()),
            Err(e) => return Err(e),
        };
        if !meta.is_dir() {
            // A link (or a stray file) in the console directory's place: unlinked, its target
            // untouched.
            return not_found_ok(fs::remove_file(&dir));
        }
        // A real directory: std's removal works relative to open directory handles (openat and
        // unlinkat with O_NOFOLLOW on Unix since the CVE-2022-21658 fix), so a link inside, or one
        // swapped in while it runs, is unlinked and never followed.
        not_found_ok(fs::remove_dir_all(&dir))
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
    /// The console profile's global assignment of `global_slot` names it.
    pub assigned: bool,
    /// The slot its `match` names, as `AssignProfile`'s scope_id ("" all, "family:<f>",
    /// "device:<id>").
    pub global_slot: String,
    pub match_family: String,
    pub match_device: String,
    /// "nintendo" when the chain holds the built-in Nintendo layout, else "standard".
    pub layout: String,
    /// Buttons this profile maps differently from its parent.
    pub remapped: u32,
    /// The resolved stick settings differ from the built-in default's.
    pub left_stick_changed: bool,
    pub right_stick_changed: bool,
    /// The resolved profile does anything the built-in default does not.
    pub changed: bool,
}

/// What `SaveProfile` answers: status, the profile id, `path: message` lines.
pub type SaveAnswer = (Status, String, Vec<String>);

/// A global assignment slot (06 §7, RUY-545): all controllers, one family, one stable device id.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub enum Slot {
    All,
    Family(String),
    Device(String),
}

impl Slot {
    /// `AssignProfile`'s scope_id: "" | "family:<f>" | "device:<id>"; `None` for anything else.
    pub fn parse(scope_id: &str) -> Option<Slot> {
        if scope_id.is_empty() {
            return Some(Slot::All);
        }
        if let Some(f) = scope_id.strip_prefix("family:") {
            return profile::valid_family(f).then(|| Slot::Family(f.to_owned()));
        }
        if let Some(d) = scope_id.strip_prefix("device:") {
            return profile::valid_device(d).then(|| Slot::Device(d.to_owned()));
        }
        None
    }

    pub fn scope_id(&self) -> String {
        match self {
            Slot::All => String::new(),
            Slot::Family(f) => format!("family:{f}"),
            Slot::Device(d) => format!("device:{d}"),
        }
    }

    /// The slot a profile's `match` names: its device, else its family, else all controllers.
    pub fn of(p: &Profile) -> Slot {
        let m = p.matches.clone().unwrap_or_default();
        match (m.device, m.family) {
            (Some(d), _) => Slot::Device(d),
            (None, Some(f)) => Slot::Family(f),
            (None, None) => Slot::All,
        }
    }

    /// The key in `_assignments.json`: "all" for all controllers, else the scope_id.
    fn key(&self) -> String {
        match self {
            Slot::All => "all".to_owned(),
            other => other.scope_id(),
        }
    }

    fn from_key(key: &str) -> Option<Slot> {
        match key {
            "all" => Some(Slot::All),
            "" => None,
            other => Slot::parse(other),
        }
    }
}

/// What a book knows of one console profile.
#[derive(Default)]
struct Shelf {
    profiles: BTreeMap<String, Profile>,
    /// The global assignments by slot.
    global: BTreeMap<Slot, String>,
    /// The Confirm button per controller (device id; RUY-603): only `South` and `East` are kept,
    /// a pad that is absent is `Family`.
    confirm: BTreeMap<String, Confirm>,
}

fn builtins() -> BTreeMap<String, Profile> {
    let swap = |from: &str, to: &str| Mapping {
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
        output: Some("xbox".to_owned()),
        mappings: Some(Vec::new()),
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
        inherits: Some(DEFAULT_ID.to_owned()),
        mappings: Some(vec![
            swap("south", "east"),
            swap("east", "south"),
            swap("west", "north"),
            swap("north", "west"),
        ]),
        ..default.clone()
    };
    [default, nintendo]
        .into_iter()
        .map(|p| (p.id.clone(), p))
        .collect()
}

/// What a read brought: the console profile's shelf, and the journal's lines about its files.
pub struct Loaded {
    shelf: Shelf,
    journal: Vec<String>,
}

/// Reads a console profile's files. It needs no `Book`, so nobody waits for the storage but who
/// asked. A garbled control file is set aside before anybody can write a new one; when that fails,
/// so does the read.
pub fn read(store: &dyn ProfileStore, console: &str) -> io::Result<Loaded> {
    let (mut loaded, garbled) = shelve(console, store.read_all(console)?);
    for (name, why) in garbled {
        let aside = store.set_aside(console, name).map_err(|e| {
            io::Error::new(e.kind(), format!("{name} {why}, setting it aside: {e}"))
        })?;
        loaded.journal.push(format!(
            "{console}/{name} {why}: kept as {aside}, starting without it"
        ));
    }
    Ok(loaded)
}

/// A control file that is no such document: its name and what is wrong.
type Garbled = (&'static str, &'static str);

/// A read under way (`Book::begin_read`).
enum Reading {
    /// Its result is taken.
    Wanted,
    /// The console profile was forgotten meanwhile: its result is dropped.
    Dropped,
    /// Dropped too, and the files were asked for again since: another read follows.
    Again,
}

/// How a read ended (`Book::end_read`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Ended {
    /// The profiles are there.
    Read,
    /// The files could not be read.
    Failed,
    /// The console profile was forgotten during the read: nothing was taken. `again`: its files
    /// were asked for since.
    Dropped { again: bool },
}

pub struct Book {
    store: Arc<dyn ProfileStore>,
    shelves: BTreeMap<String, Shelf>,
    reading: BTreeMap<String, Reading>,
    builtins: BTreeMap<String, Profile>,
    journal: Vec<String>,
    /// Consoles whose last read failed and was journaled (the streak ends with a read that works).
    unreadable: BTreeSet<String>,
}

impl Default for Book {
    fn default() -> Self {
        Book::new(Arc::new(MemStore::default()))
    }
}

/// The chain of `id` from itself to `default`, or why it cannot be walked.
fn walk<'a>(
    id: &str,
    stored: &'a BTreeMap<String, Profile>,
    builtins: &'a BTreeMap<String, Profile>,
) -> Result<Vec<&'a Profile>, (Status, String)> {
    let mut chain = Vec::new();
    let mut seen = BTreeSet::new();
    let mut cur = id.to_owned();
    loop {
        let Some(p) = stored.get(&cur).or_else(|| builtins.get(&cur)) else {
            return Err((Status::Invalid, format!("no profile \"{cur}\"")));
        };
        seen.insert(cur.clone());
        chain.push(p);
        if cur == DEFAULT_ID {
            return Ok(chain);
        }
        let next = p.inherits.clone().unwrap_or_else(|| DEFAULT_ID.to_owned());
        if seen.contains(&next) {
            return Err((
                Status::NotAllowed,
                format!("\"{id}\" would inherit from itself through \"{next}\""),
            ));
        }
        if chain.len() > MAX_LEVELS {
            return Err((
                Status::NotAllowed,
                format!("\"{id}\" would inherit through more than {MAX_LEVELS} levels"),
            ));
        }
        cur = next;
    }
}

/// The shelf the files of a console profile make: every file is checked, one that fails is journaled
/// and not used (it stays on disk). Apart from it, the control files that are garbled as a whole.
fn shelve(console: &str, files: Files) -> (Loaded, Vec<Garbled>) {
    let mut garbled = Vec::new();
    let builtins = builtins();
    let mut journal = Vec::new();
    let mut shelf = Shelf::default();
    // (slot, id); no slot for the one assignment of a file older than RUY-545, placed by its
    // profile's match once the profiles are read.
    let mut global: Vec<(Option<Slot>, String)> = Vec::new();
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
        let value = serde_json::from_str::<serde_json::Value>(text).ok();
        match value.as_ref().map(|v| (v.is_object(), v.get("global"))) {
            // {"global": "<id>"}: the one assignment of a file older than RUY-545.
            Some((true, Some(serde_json::Value::String(g)))) if profile::valid_id(g) => {
                global.push((None, g.clone()))
            }
            // {"global": {"all": "<id>", "family:<f>": "<id>", "device:<id>": "<id>"}}
            Some((true, Some(serde_json::Value::Object(slots)))) => {
                for (key, id) in slots {
                    match (Slot::from_key(key), id.as_str()) {
                        (Some(slot), Some(id)) if profile::valid_id(id) => {
                            global.push((Some(slot), id.to_owned()))
                        }
                        _ => journal.push(format!(
                            "{console}/{ASSIGNMENTS}: the slot \"{key}\" is no assignment: not used"
                        )),
                    }
                }
            }
            Some((true, None)) => {}
            _ => garbled.push((ASSIGNMENTS, "is not an assignment file")),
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
            Ok(p) => {
                shelf.profiles.insert(p.id.clone(), p);
            }
            Err(errors) => journal.push(format!(
                "profile file {console}/{name} refused: {}",
                errors.join("; ")
            )),
        }
    }
    // A chain that a hand-edited file broke is not used either (the files stay).
    let broken: Vec<(String, String)> = shelf
        .profiles
        .keys()
        .filter_map(|id| {
            walk(id, &shelf.profiles, &builtins)
                .err()
                .map(|(_, why)| (id.clone(), why))
        })
        .collect();
    for (id, why) in broken {
        journal.push(format!("profile {console}/{id} not used: {why}"));
        shelf.profiles.remove(&id);
    }
    for (slot, g) in global {
        let Some(p) = shelf.profiles.get(&g).or_else(|| builtins.get(&g)) else {
            journal.push(format!(
                "{console}: the global profile \"{g}\" does not exist"
            ));
            continue;
        };
        if !matches!(p.scope, Scope::Builtin | Scope::Global) {
            journal.push(format!(
                "{console}: \"{g}\" is not a global profile: not assigned"
            ));
            continue;
        }
        // The one assignment of an older file takes the slot its profile's match names.
        let own = Slot::of(p);
        let slot = slot.unwrap_or_else(|| own.clone());
        if slot != own {
            journal.push(format!(
                "{console}: \"{g}\" does not match the slot \"{}\": not assigned",
                slot.key()
            ));
            continue;
        }
        shelf.global.insert(slot, g);
    }
    (Loaded { shelf, journal }, garbled)
}

/// The settings file's `{"confirm_buttons": {"<device>": "south" | "east"}}` (RUY-603). A bad
/// entry is journaled and not used; "family" is the same as no entry. The profile-wide
/// `confirm_button` of RUY-40 is dropped (a pre-release draft): every pad is "family" until
/// it is set again, and the next write leaves it out. An error is what is wrong with the whole.
fn confirm_buttons_of(
    console: &str,
    name: &str,
    v: &serde_json::Value,
    journal: &mut Vec<String>,
) -> Result<BTreeMap<String, Confirm>, &'static str> {
    let mut out = BTreeMap::new();
    if let Some(old) = v.get("confirm_button") {
        journal.push(format!(
            "{console}/{name}: the profile-wide confirm_button {old} is dropped (per controller since RUY-603)"
        ));
    }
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
            reading: BTreeMap::new(),
            builtins: builtins(),
            journal: Vec::new(),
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
        if self.is_read(console) {
            return false;
        }
        match self.reading.get_mut(console) {
            None => {
                self.reading.insert(console.to_owned(), Reading::Wanted);
                true
            }
            Some(Reading::Wanted) => false,
            Some(dropped) => {
                *dropped = Reading::Again;
                false
            }
        }
    }

    /// The end of the read that `begin_read` asked for. A console profile that cannot be read is
    /// journaled once per failure streak: the shell may ask for it again and again.
    pub fn end_read(&mut self, console: &str, read: io::Result<Loaded>) -> Ended {
        match self.reading.remove(console) {
            Some(Reading::Wanted) => {}
            Some(Reading::Again) => return Ended::Dropped { again: true },
            Some(Reading::Dropped) | None => return Ended::Dropped { again: false },
        }
        match read {
            Ok(Loaded { shelf, journal }) => {
                self.unreadable.remove(console);
                self.journal.extend(journal);
                self.shelves.insert(console.to_owned(), shelf);
                Ended::Read
            }
            Err(e) => {
                if self.unreadable.insert(console.to_owned()) {
                    self.journal
                        .push(format!("reading the profiles of {console} failed: {e}"));
                }
                Ended::Failed
            }
        }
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
            self.journal
                .push(format!("saving the settings of {console} failed: {e}"));
            return Status::Failed;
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

    fn resolved(&self, console: &str, id: &str) -> Resolved {
        match walk(id, &self.shelf(console).profiles, &self.builtins) {
            Ok(mut chain) => {
                chain.reverse();
                Resolved::merge(&chain)
            }
            Err(_) => Resolved::default(),
        }
    }

    fn summary(&self, console: &str, p: &Profile) -> Summary {
        let shelf = self.shelf(console);
        let chain: Vec<String> = walk(&p.id, &shelf.profiles, &self.builtins)
            .map(|c| c.iter().map(|p| p.id.clone()).collect())
            .unwrap_or_default();
        let resolved = self.resolved(console, &p.id);
        let engine = Engine::compile(&resolved);
        let parent = match &p.scope {
            Scope::Builtin if p.id == DEFAULT_ID => Engine::default(),
            _ => Engine::compile(
                &self.resolved(console, p.inherits.as_deref().unwrap_or(DEFAULT_ID)),
            ),
        };
        let m = p.matches.clone().unwrap_or_default();
        let slot = Slot::of(p);
        Summary {
            id: p.id.clone(),
            name: p.name.clone(),
            scope: p.scope.kind().to_owned(),
            scope_id: p.scope.scope_id().to_owned(),
            inherits: p.inherits.clone().unwrap_or_default(),
            builtin: p.scope == Scope::Builtin,
            assigned: shelf.global.get(&slot) == Some(&p.id),
            global_slot: slot.scope_id(),
            match_family: m.family.unwrap_or_default(),
            match_device: m.device.unwrap_or_default(),
            layout: if chain.iter().any(|id| id == NINTENDO_ID) {
                "nintendo"
            } else {
                "standard"
            }
            .to_owned(),
            remapped: engine.buttons_differing(&parent) as u32,
            left_stick_changed: resolved.left != StickSettings::default(),
            right_stick_changed: resolved.right != StickSettings::default(),
            changed: engine != Engine::default(),
        }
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
                Status::NotAllowed,
                &id,
                format!("/: at most {MAX_PROFILES} profiles per console profile"),
            );
        }
        if let Some(parent) = &p.inherits {
            if parent != &id && self.profile(console, parent).is_none() {
                return refuse(
                    Status::Invalid,
                    &id,
                    format!("/inherits: no profile \"{parent}\""),
                );
            }
        }
        // The chains with the new profile in place: its own, and every profile's that inherits.
        let mut trial = shelf.profiles.clone();
        trial.insert(id.clone(), p.clone());
        for other in trial.keys() {
            if let Err((status, why)) = walk(other, &trial, &self.builtins) {
                return refuse(status, &id, format!("/inherits: {why}"));
            }
        }
        if let Err(e) = self
            .store
            .write(console, &format!("{id}.json"), &p.to_json())
        {
            self.journal
                .push(format!("saving profile {console}/{id} failed: {e}"));
            return (Status::Failed, id, Vec::new());
        }
        // An assigned profile whose match now names another slot leaves its old one (the file is
        // written; an assignment that cannot be written is inert, as a mismatched slot never
        // applies, and is dropped at the next load).
        let own = Slot::of(&p);
        let stale: Vec<Slot> = self
            .shelf(console)
            .global
            .iter()
            .filter(|(slot, g)| **g == id && **slot != own)
            .map(|(slot, _)| slot.clone())
            .collect();
        if let Some(shelf) = self.shelves.get_mut(console) {
            shelf.profiles.insert(id.clone(), p);
        }
        if !stale.is_empty() {
            let mut global = self.shelf(console).global.clone();
            for slot in stale {
                global.remove(&slot);
            }
            self.write_assignments(console, global);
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
        let Some(gone) = self.shelf(console).profiles.get(id).cloned() else {
            return Status::UnknownProfile;
        };
        // Children first: they inherit from its parent now and keep their overrides.
        let children: Vec<Profile> = self
            .shelf(console)
            .profiles
            .values()
            .filter(|p| p.inherits.as_deref() == Some(id))
            .cloned()
            .collect();
        for mut child in children {
            child.inherits = gone.inherits.clone();
            if let Err(e) =
                self.store
                    .write(console, &format!("{}.json", child.id), &child.to_json())
            {
                self.journal
                    .push(format!("re-parenting {console}/{} failed: {e}", child.id));
                return Status::Failed;
            }
            if let Some(shelf) = self.shelves.get_mut(console) {
                shelf.profiles.insert(child.id.clone(), child);
            }
        }
        let mut global = self.shelf(console).global.clone();
        let before = global.len();
        global.retain(|_, g| g != id);
        if global.len() != before {
            let status = self.write_assignments(console, global);
            if status != Status::Ok {
                return status;
            }
        }
        if let Err(e) = self.store.remove(console, &format!("{id}.json")) {
            self.journal
                .push(format!("deleting profile {console}/{id} failed: {e}"));
            return Status::Failed;
        }
        if let Some(shelf) = self.shelves.get_mut(console) {
            shelf.profiles.remove(id);
        }
        Status::Ok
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
        // A read under way may have seen the files that are gone now.
        if let Some(reading @ Reading::Wanted) = self.reading.get_mut(console) {
            *reading = Reading::Dropped;
        }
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

    /// `{"global": {"all": "<id>", "family:<f>": "<id>", "device:<id>": "<id>"}}`, written whole
    /// before it applies.
    fn write_assignments(&mut self, console: &str, global: BTreeMap<Slot, String>) -> Status {
        let slots: serde_json::Map<String, serde_json::Value> = global
            .iter()
            .map(|(slot, g)| (slot.key(), serde_json::Value::from(g.as_str())))
            .collect();
        let text = serde_json::json!({ "global": slots });
        if let Err(e) = self.store.write(console, ASSIGNMENTS, &text.to_string()) {
            self.journal
                .push(format!("saving the assignments of {console} failed: {e}"));
            return Status::Failed;
        }
        if let Some(shelf) = self.shelves.get_mut(console) {
            shelf.global = global;
        }
        Status::Ok
    }

    /// `AssignProfile`; only the global scope today (platform and game: RUY-43). One slot at a
    /// time (`scope_id`, `Slot::parse`); the profile's match must name that slot.
    pub fn assign(&mut self, console: &str, scope: &str, scope_id: &str, id: &str) -> Status {
        if scope != "global" {
            return Status::Invalid;
        }
        let Some(slot) = Slot::parse(scope_id) else {
            return Status::Invalid;
        };
        if let Err(status) = self.loaded(console) {
            return status;
        }
        let mut global = self.shelf(console).global.clone();
        if id.is_empty() {
            global.remove(&slot);
            return self.write_assignments(console, global);
        }
        match self.profile(console, id) {
            None => Status::UnknownProfile,
            Some(p) if !matches!(p.scope, Scope::Builtin | Scope::Global) => Status::Invalid,
            Some(p) if Slot::of(p) != slot => Status::Invalid,
            Some(_) => {
                global.insert(slot, id.to_owned());
                self.write_assignments(console, global)
            }
        }
    }

    /// The profile that applies to a pad (`family`, stable id `device`; "" for none): the one
    /// assigned to its device's slot, else its family's, else all controllers', else `default`.
    /// A slot's profile counts only while its match names that slot and fits the pad.
    fn applying(&self, console: &str, family: &str, device: &str) -> String {
        let shelf = self.shelf(console);
        let fits = |p: &Profile| match &p.matches {
            None => true,
            Some(m) => {
                m.family.as_deref().is_none_or(|f| f == family)
                    && m.device.as_deref().is_none_or(|d| d == device)
            }
        };
        let mut slots = Vec::with_capacity(3);
        if !device.is_empty() {
            slots.push(Slot::Device(device.to_owned()));
        }
        if !family.is_empty() {
            slots.push(Slot::Family(family.to_owned()));
        }
        slots.push(Slot::All);
        slots
            .into_iter()
            .find_map(|slot| {
                shelf
                    .global
                    .get(&slot)
                    .and_then(|g| self.profile(console, g))
                    .filter(|p| Slot::of(p) == slot && fits(p))
                    .map(|p| p.id.clone())
            })
            .unwrap_or_else(|| DEFAULT_ID.to_owned())
    }

    /// `GetEffectiveProfile`: the merged profile as one document and its chain, most specific
    /// first.
    pub fn effective(
        &self,
        console: &str,
        family: &str,
        device: &str,
    ) -> Result<(String, Vec<String>), Status> {
        self.loaded(console)?;
        let id = self.applying(console, family, device);
        self.effective_of(console, &id)
    }

    /// `GetEffectiveProfile` for a first-party app, whose pads ignore the assignments (RUY-1789):
    /// the built-in `default`, as the router runs it for that app.
    pub fn effective_default(&self, console: &str) -> Result<(String, Vec<String>), Status> {
        self.loaded(console)?;
        self.effective_of(console, DEFAULT_ID)
    }

    /// The merged document and chain of the profile `id` (loaded).
    fn effective_of(&self, console: &str, id: &str) -> Result<(String, Vec<String>), Status> {
        let shelf = self.shelf(console);
        let chain = walk(id, &shelf.profiles, &self.builtins).map_err(|_| Status::Failed)?;
        let ids = chain.iter().map(|p| p.id.clone()).collect();
        let top = chain[0].clone();
        let flat = self.resolved(console, id).flatten(&top);
        Ok((flat.to_json(), ids))
    }

    /// The engine for a pad of `console` (the default one while its profiles are not read).
    pub fn engine_for(&self, console: &str, family: &str, device: &str) -> Engine {
        let id = self.applying(console, family, device);
        Engine::compile(&self.resolved(console, &id))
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
    fn inheritance_needs_a_parent_and_refuses_cycles_and_depth() {
        let mut b = book();
        let (status, _, errors) = b.save("p1", &profile("a", r#""inherits":"ghost""#));
        assert_eq!(status, Status::Invalid);
        assert_eq!(errors, vec!["/inherits: no profile \"ghost\""]);
        assert_eq!(
            b.save("p1", &profile("a", r#""inherits":"nintendo""#)).0,
            Status::Ok
        );
        assert_eq!(
            b.save("p1", &profile("b", r#""inherits":"a""#)).0,
            Status::Ok
        );
        // a -> b -> a
        let (status, _, errors) = b.save("p1", &profile("a", r#""inherits":"b""#));
        assert_eq!(status, Status::NotAllowed);
        assert!(
            errors[0].contains("would inherit from itself"),
            "{errors:?}"
        );
        // Eight links are fine: c1 -> c2 -> ... -> c8 -> default.
        let mut b = book();
        for n in (1..=8).rev() {
            let extra = if n == 8 {
                String::new()
            } else {
                format!(r#""inherits":"c{}""#, n + 1)
            };
            assert_eq!(
                b.save("p1", &profile(&format!("c{n}"), &extra)).0,
                Status::Ok,
                "c{n}"
            );
        }
        // A ninth on top is refused...
        let (status, _, errors) = b.save("p1", &profile("c0", r#""inherits":"c1""#));
        assert_eq!(status, Status::NotAllowed);
        assert!(errors[0].contains("more than 8 levels"), "{errors:?}");
        // ... and so is a change below that would push a descendant over.
        assert_eq!(
            b.save("p1", &profile("c8", r#""inherits":"nintendo""#)).0,
            Status::NotAllowed
        );
    }

    #[test]
    fn deleting_a_parent_reparents_its_children() {
        let mut b = book();
        b.save(
            "p1",
            &profile(
                "base",
                r#""inherits":"nintendo","settings":{"trigger_threshold":0.2}"#,
            ),
        );
        b.save("p1", &profile("kid", r#""inherits":"base","mappings":[{"from":"l1","to":{"type":"button","code":"r1"}}]"#));
        assert_eq!(b.delete("p1", "base"), Status::Ok);
        let kid = profile::parse(&b.get("p1", "kid").unwrap()).unwrap();
        assert_eq!(kid.inherits.as_deref(), Some("nintendo"));
        assert_eq!(kid.mappings.unwrap().len(), 1, "keeps its overrides");
        let s = b
            .list("p1")
            .unwrap()
            .into_iter()
            .find(|s| s.id == "kid")
            .unwrap();
        assert_eq!(s.layout, "nintendo");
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
        let pad = |b: &mut Book, family: &str, device: &str| b.engine_for("p1", family, device);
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
        let (json, chain) = b.effective("p1", "playstation", "x").unwrap();
        assert_eq!(chain, ["ps", "default"]);
        assert!(json.contains("\"inner_deadzone\": 0.08"), "{json}");
        let (_, chain) = b.effective("p1", "xbox", "x").unwrap();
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
            .any(|s| s.id == "nintendo" && s.assigned && s.global_slot.is_empty()));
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
        let game = r#"{"schema_version":1,"id":"g","name":"G","scope":{"type":"game","game_id":"org.example.Game"}}"#;
        assert_eq!(b.save("p1", game).0, Status::Ok);
        assert_eq!(b.assign("p1", "global", "", "g"), Status::Invalid);
        // Deleting the assigned profile removes the assignment.
        b.assign("p1", "global", "family:playstation", "ps");
        b.delete("p1", "ps");
        assert_eq!(
            b.effective("p1", "playstation", "x").unwrap().1,
            ["default"]
        );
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
        Engine::compile(&b.resolved("p1", id))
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
        assert_eq!(b.engine_for("p1", "playstation", A), ea, "A: its device's");
        assert_eq!(b.engine_for("p1", "nintendo", B), en, "B: its family's");
        assert_eq!(
            b.engine_for("p1", "nintendo", A),
            ea,
            "the device's slot over the family's"
        );
        assert_eq!(
            b.engine_for("p1", "xbox", "usb-045e-0b12-8e01c2d4a9f3"),
            Engine::default(),
            "a third pad: nothing applies"
        );
        assert_eq!(
            b.effective("p1", "playstation", A).unwrap().1,
            ["a", "default"]
        );
        assert_eq!(
            b.effective("p1", "nintendo", B).unwrap().1,
            ["n", "default"]
        );
        // All controllers' slot is under both.
        assert_eq!(b.assign("p1", "global", "", "every"), Status::Ok);
        let every = engine_of(&b, "every");
        assert_eq!(
            b.engine_for("p1", "xbox", "usb-045e-0b12-8e01c2d4a9f3"),
            every
        );
        assert_eq!(b.engine_for("p1", "playstation", A), ea);
        assert_eq!(b.engine_for("p1", "nintendo", B), en);
        let slots = |b: &mut Book| -> Vec<(String, String)> {
            b.list("p1")
                .unwrap()
                .into_iter()
                .filter(|s| s.assigned)
                .map(|s| (s.global_slot, s.id))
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
        assert_eq!(b.engine_for("p1", "playstation", A), ea, "A keeps its own");
        assert_eq!(b.engine_for("p1", "nintendo", B), every, "B falls to all");
        // Emptying a slot that is already empty is "ok" and changes nothing.
        assert_eq!(b.assign("p1", "global", "family:nintendo", ""), Status::Ok);
        assert_eq!(b.engine_for("p1", "nintendo", B), every);
        assert_eq!(b.engine_for("p1", "playstation", A), ea);
        assert_eq!(b.assign("p1", "global", "", ""), Status::Ok);
        assert_eq!(b.engine_for("p1", "nintendo", B), Engine::default());
        assert_eq!(b.engine_for("p1", "playstation", A), ea);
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
        assert_eq!(b.engine_for("p1", "nintendo", B), engine_of(&b, "n2"));
        assert_eq!(b.engine_for("p1", "playstation", A), ea);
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
            b.engine_for("p1", "nintendo", A),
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
        assert_eq!(b.engine_for("p1", "nintendo", "x"), every);
        assert_eq!(
            b.engine_for("p1", "playstation", "x"),
            every,
            "not assigned"
        );
        let n = b
            .list("p1")
            .unwrap()
            .into_iter()
            .find(|s| s.id == "n")
            .unwrap();
        assert_eq!(
            (n.assigned, n.global_slot.as_str()),
            (false, "family:playstation")
        );
        // The file says so too.
        let copy = files(&b)
            .iter()
            .fold(MemStore::default(), |store, (name, text)| {
                store.with("p1", name, text)
            });
        let mut again = opened(copy);
        assert_eq!(again.engine_for("p1", "nintendo", "x"), every);
        assert!(again.take_journal().is_empty());
        // A save that keeps the match keeps the slot.
        assert_eq!(b.save("p1", &swap_to("every", "south", "")).0, Status::Ok);
        assert!(b
            .list("p1")
            .unwrap()
            .iter()
            .any(|s| s.id == "every" && s.assigned));
    }

    // The Dell's p1 before RUY-545: one assignment, `controls`, whose match names Nintendo pads.
    #[test]
    fn an_assignment_file_from_before_the_slots_still_loads() {
        let store = MemStore::default()
            .with(
                "p1",
                "controls.json",
                r#"{"id":"controls","match":{"family":"nintendo"},"name":"Controls in games","schema_version":1,"scope":{"type":"global"},"settings":{"left_stick":{"inner_deadzone":0.2}}}"#,
            )
            .with("p1", ASSIGNMENTS, r#"{"global":"controls"}"#);
        let mut b = opened(store);
        let controls = engine_of(&b, "controls");
        assert_ne!(controls, Engine::default());
        assert_eq!(
            b.engine_for("p1", "nintendo", "bluetooth-057e-2009-b7c0e1f2a3d4"),
            controls,
            "the Wii U Pro: the family's slot"
        );
        assert_eq!(
            b.engine_for("p1", "playstation", "bluetooth-054c-0ce6-3f2a9c41d0b7"),
            Engine::default(),
            "the DualSense"
        );
        let s = b
            .list("p1")
            .unwrap()
            .into_iter()
            .find(|s| s.id == "controls")
            .unwrap();
        assert!(s.assigned);
        assert_eq!(s.global_slot, "family:nintendo");
        assert!(b.take_journal().is_empty());
        // One without a match: all controllers'; a built-in too.
        for (file, id) in [
            (r#"{"global":"plain"}"#, "plain"),
            (r#"{"global":"nintendo"}"#, "nintendo"),
        ] {
            let store = MemStore::default()
                .with("p1", "plain.json", &profile("plain", ""))
                .with("p1", ASSIGNMENTS, file);
            let b = opened(store);
            let s = b
                .list("p1")
                .unwrap()
                .into_iter()
                .find(|s| s.id == id)
                .unwrap();
            assert!(s.assigned && s.global_slot.is_empty(), "{file}");
        }
        // The next assignment writes the slots.
        assert_eq!(b.assign("p1", "global", "", "nintendo"), Status::Ok);
        assert_eq!(
            files(&b)[ASSIGNMENTS],
            r#"{"global":{"all":"nintendo","family:nintendo":"controls"}}"#
        );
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
        assert_eq!(b.engine_for("p1", "nintendo", "x"), engine_of(&b, "n"));
        assert_eq!(b.engine_for("p1", "xbox", "y"), Engine::default());
        let journal = b.take_journal().join("\n");
        for needle in [
            "\"n\" does not match the slot \"all\"",
            "the slot \"family:sega\" is no assignment",
            "the slot \"\" is no assignment",
            "the slot \"family:xbox\" is no assignment",
            "the global profile \"ghost\" does not exist",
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
    fn at_most_64_profiles_per_console_profile() {
        let mut b = book();
        for n in 0..MAX_PROFILES {
            assert_eq!(b.save("p1", &profile(&format!("p{n}"), "")).0, Status::Ok);
        }
        let (status, _, errors) = b.save("p1", &profile("one-more", ""));
        assert_eq!(status, Status::NotAllowed);
        assert!(errors[0].contains("at most 64"));
        assert_eq!(
            b.save("p1", &profile("p3", r#""description":"again""#)).0,
            Status::Ok,
            "replacing is fine"
        );
    }

    #[test]
    fn files_are_validated_on_load_and_bad_ones_are_not_used() {
        let loop1 = profile("loop1", r#""inherits":"loop2""#);
        let loop2 = profile("loop2", r#""inherits":"loop1""#);
        let store = [
            ("good.json", profile("good", r#""inherits":"nintendo""#)),
            ("bad.json", r#"{"schema_version":1,"id":"bad"}"#.to_owned()),
            ("other.json", profile("renamed", "")),
            ("nintendo.json", profile("nintendo", "")),
            ("loop1.json", loop1),
            ("loop2.json", loop2),
            ("huge.json", " ".repeat(profile::MAX_BYTES + 1)),
            (ASSIGNMENTS, r#"{"global":"good"}"#.to_owned()),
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
            "loop1 not used",
            "huge.json refused: /: 65537 bytes, larger than 65536",
        ] {
            assert!(journal.contains(needle), "{needle:?} not in {journal}");
        }
    }

    /// RUY-603: the settings document holds one entry per pad with a choice, written whole; the
    /// profile-wide value of RUY-40 is not written again.
    #[test]
    fn the_confirm_buttons_are_written_per_pad() {
        let store = MemStore::default().with("p1", SETTINGS, r#"{"confirm_button":"east"}"#);
        let mut b = opened(store);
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
        assert_eq!(b.engine_for("p1", "xbox", "pad"), Engine::default());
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
        let empty = || Ok(shelve("p1", Files::default()).0);
        assert_eq!(b.end_read("p1", empty()), Ended::Read);
        assert!(!b.begin_read("p1"), "read once");
        // One that failed is asked for again.
        assert_eq!(b.end_read("p2", Err(io::Error::other("no"))), Ended::Failed);
        assert!(b.begin_read("p2"));
        // An end nobody waits for brings nothing.
        assert_eq!(b.end_read("p3", empty()), Ended::Dropped { again: false });
        assert!(!b.is_read("p3"));
    }

    #[test]
    fn a_forget_during_a_read_drops_what_it_brings() {
        let mut b = Book::new(Arc::new(MemStore::default().with(
            "p1",
            "mine.json",
            &profile("mine", ""),
        )));
        for asked_again in [false, true] {
            assert!(b.begin_read("p1"));
            let late = read(&*b.store, "p1");
            assert_eq!(b.forget("p1"), Status::Ok);
            if asked_again {
                assert!(!b.begin_read("p1"), "the late one is still under way");
                assert_eq!(b.forget("p1"), Status::Ok);
            }
            let ended = Ended::Dropped { again: asked_again };
            assert_eq!(b.end_read("p1", late), ended);
            assert!(!b.is_read("p1"));
        }
        assert_eq!(ids(&mut b), ["default", "nintendo"]);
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
            let engine = engine_of(&b, "mine");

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
            assert_eq!(b.engine_for("p1", "xbox", "pad"), Engine::default());
            assert_eq!(b.assign("p1", "global", "", "nintendo"), Status::Failed);
            assert_eq!(b.save("p1", &mine).0, Status::Failed);
            drop(shut);

            assert_eq!(files(&b), before, "{name}");
            b.read_now("p1");
            assert_eq!(b.engine_for("p1", "xbox", "pad"), engine);
            assert_eq!(b.confirm_button("p1", "pad"), Confirm::East);
        }
    }

    #[test]
    fn a_garbled_control_file_is_kept_aside_and_the_profile_starts_without_it() {
        for (name, text) in [
            (ASSIGNMENTS, &br#"{"global":{"all":"nin"#[..]),
            (ASSIGNMENTS, br#"{"global":7}"#),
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

    #[test]
    fn the_control_files_are_read_however_many_profile_files_there_are() {
        for profiles in [1, MAX_PROFILE_ENTRIES + 40] {
            let dir = tempfile::tempdir().unwrap();
            let p1 = dir.path().join("p1");
            fs::create_dir_all(&p1).unwrap();
            for n in 0..profiles {
                fs::write(p1.join(format!("A{n}.json")), "").unwrap();
            }
            fs::write(p1.join(ASSIGNMENTS), "a").unwrap();
            fs::write(p1.join(SETTINGS), "s").unwrap();
            let files = DirStore::new(dir.path().to_owned()).read_all("p1").unwrap();
            assert_eq!(files.assignments.as_deref(), Some("a"));
            assert_eq!(files.settings.as_deref(), Some("s"));
            // They are no profiles, but each may take the place of one in what is looked at.
            assert!(files.profiles.iter().all(|(name, _)| name.starts_with('A')));
            assert!(files.profiles.len() >= profiles.min(MAX_PROFILE_ENTRIES - 2));
        }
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
