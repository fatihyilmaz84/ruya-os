//! Every order of the changes of one game with two faults, and what is left after each (RUY-2277): a Move
//! there and back, a SetSystem, a Delete, an import, another game's index write, a look, a restart and a power cut,
//! as often as one likes and in any order, with a fault at any step of any two of them. From every state
//! that can be reached so:
//!
//! - after a restart, after a power cut, and without either, once the index is written again and the looks that
//!   were asked for are over, there is **exactly one complete copy** of each game the index lists, where it lists it,
//!   nothing else of any game, and an empty plan;
//! - no change but a Delete makes any version of the index lose the game.
//!
//! The changes are the service's own code. The state files are in memory and the folders are real, with one small
//! file for a game, and nothing is flushed: a state that was seen is not looked at twice, so the orders have no
//! length limit. About 28 000 runs, in 14 s on Linux and 30 s on Windows.
//!
//! What it does not have: a rename or a removal that a power cut undoes (each is flushed before the next step
//! relies on it, which `relocate.rs` and `drive_sets.rs` test), and two changes at one time.

use std::cell::{Cell, RefCell};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::io;
use std::panic::{catch_unwind, resume_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use crate::collection::{Collection, IndexWrite, Shared};
use crate::fsio::{CollectionDir, CollectionFs, OpenSet, SetFolders, StateStore};
use crate::index::{Change, Index, PlaceChange};
use crate::jobs::Control;
use crate::layout;
use crate::locations::{look, marker_text, DriveSource, OpenDrive, HOME, MARKER};
use crate::manage::delete;
use crate::mover::{import, Job};
use crate::pending::{parse_pending, pending_text, settle_left, sweep};
use crate::relocate::{relocate, Limits, Move};
use crate::set_system::set_system;
use crate::testsupport::{
    id, plug_into, systems, volume, FakeStage, ADDED, HELPER, MEDIA, PLACE, PLACE_UUID,
};
use ruya_fs::{Dir, Space};
use ruya_ids::ENTRY_ID_BYTES;
use ruya_romimport_wire::wire::Wanted;
use ruya_systems::Systems;

/// The game, and the one an import brings: the byte its id is made of, its file and the bytes in it.
const GAME: (u8, &str, &[u8]) = (1, "Game.nes", b"rom");
const OTHER: (u8, &str, &[u8]) = (2, "Other.nes", b"other");

/// The drive's name, and the other one [`Act::Write`] gives it.
const NAMES: (&str, &str) = ("STICK", "OTHER");

/// What a step of a change is, which says what can go wrong with it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Step {
    /// A state file is written.
    Write,
    /// A folder is made, renamed or flushed, or the state folder or a drive flushed.
    Folder,
    /// A set folder is removed.
    Remove,
    /// A drive is opened, which comes before all that is done there; whether anything is another than at the
    /// open before.
    Open(bool),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Fault {
    /// It reports an error and did nothing.
    Fails,
    /// It reports an error, and is done, or for a removal half done.
    FailsDone,
    /// The process dies before it.
    Dies,
    /// The process dies when it is done (or half done), and not flushed.
    DiesDone,
    /// The drive is pulled.
    Pulled,
}

impl Step {
    fn faults(self) -> &'static [Fault] {
        use Fault::*;
        match self {
            Step::Write => &[Fails, FailsDone, Dies, DiesDone],
            Step::Remove => &[Fails, FailsDone, Dies],
            Step::Folder => &[Fails, Dies],
            Step::Open(true) => &[Pulled, Dies],
            // As the one before it.
            Step::Open(false) => &[],
        }
    }
}

/// What the process that dies leaves its thread with.
struct Died;

fn die() -> ! {
    // Without the panic's message, which would be thousands.
    resume_unwind(Box::new(Died))
}

/// The steps of one change, and the fault at one of them.
#[derive(Default)]
struct Steps {
    fault: Option<(usize, Fault)>,
    taken: RefCell<Vec<Step>>,
    is_pulled: Cell<bool>,
}

impl Steps {
    /// The next step; its fault, when it has one.
    fn next(&self, step: Step) -> Option<Fault> {
        self.taken.borrow_mut().push(step);
        let n = self.taken.borrow().len();
        self.fault.filter(|(at, _)| *at == n).map(|(_, how)| how)
    }

    /// The next step is `act`, whole or not at all.
    fn take<T>(&self, step: Step, act: impl FnOnce() -> io::Result<T>) -> io::Result<T> {
        match self.next(step) {
            None => act(),
            Some(Fault::Dies) => die(),
            Some(_) => Err(io::Error::other("a fault")),
        }
    }
}

/// `index.json` and `pending.json`.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
struct Texts {
    index: String,
    plan: String,
}

/// The state folder: what is read there, and what is there after a power cut.
struct Memory<'s> {
    steps: &'s Steps,
    now: Texts,
    lasting: Texts,
}

impl Memory<'_> {
    /// A write is a rename and its flush, which flushes the renames before it too.
    fn write(&mut self, set: impl FnOnce(&mut Texts)) -> io::Result<()> {
        let fault = self.steps.next(Step::Write);
        match fault {
            Some(Fault::Dies) => die(),
            Some(Fault::Fails) => return Err(io::Error::other("a fault")),
            _ => set(&mut self.now),
        }
        match fault {
            None => {
                self.lasting = self.now.clone();
                Ok(())
            }
            Some(Fault::DiesDone) => die(),
            Some(_) => Err(io::Error::other("a fault")),
        }
    }
}

impl StateStore for Memory<'_> {
    fn write_index(&mut self, text: &str) -> io::Result<()> {
        self.write(|texts| texts.index = text.to_owned())
    }
    fn write_pending(&mut self, text: &str) -> io::Result<()> {
        self.write(|texts| texts.plan = text.to_owned())
    }
    fn read_pending(&self) -> io::Result<Option<String>> {
        Ok(Some(self.now.plan.clone()))
    }
    fn read_index(&self) -> io::Result<Option<String>> {
        Ok(Some(self.now.index.clone()))
    }
    fn flush(&mut self) -> io::Result<()> {
        self.steps.take(Step::Folder, || Ok(()))?;
        self.lasting = self.now.clone();
        Ok(())
    }
}

/// The internal collection.
struct Console<'s> {
    steps: &'s Steps,
    root: PathBuf,
    dir: CollectionDir,
}

impl SetFolders for Console<'_> {
    fn remove_set(&mut self, dir: &str, name: &str) -> io::Result<()> {
        let set = self.root.join(dir).join(name);
        if !set.exists() {
            return Ok(());
        }
        let fault = self.steps.next(Step::Remove);
        match fault {
            None => return self.dir.remove_set(dir, name),
            Some(Fault::FailsDone | Fault::DiesDone) => {
                for file in std::fs::read_dir(&set)? {
                    std::fs::remove_file(file?.path())?;
                }
            }
            Some(_) => {}
        }
        match fault {
            Some(Fault::Dies | Fault::DiesDone) => die(),
            _ => Err(io::Error::other("a fault")),
        }
    }
    fn is_there(&mut self, dir: &str, name: &str) -> io::Result<bool> {
        self.dir.is_there(dir, name)
    }
    fn open_set(&mut self, dir: &str, name: &str) -> io::Result<Dir> {
        self.dir.open_set(dir, name)
    }
    fn place_set(&mut self, dir: &str, id: &str) -> io::Result<()> {
        let to = &mut self.dir;
        self.steps.take(Step::Folder, || to.place_set(dir, id))
    }
    fn move_set(&mut self, from: &str, to: &str, id: &str) -> io::Result<()> {
        let dir = &mut self.dir;
        self.steps.take(Step::Folder, || dir.move_set(from, to, id))
    }
    fn flush_moves(&mut self, _: &BTreeSet<&str>) -> io::Result<()> {
        self.steps.take(Step::Folder, || Ok(()))
    }
}

impl CollectionFs for Console<'_> {
    type Set = OpenSet;
    type Member = std::fs::File;
    fn start_set(&mut self, dir: &str, id: &str) -> io::Result<OpenSet> {
        let to = &mut self.dir;
        self.steps.take(Step::Folder, || to.start_set(dir, id))
    }
    fn create(&mut self, set: &OpenSet, name: &str) -> io::Result<std::fs::File> {
        let to = &mut self.dir;
        self.steps.take(Step::Folder, || to.create(set, name))
    }
    fn finish(&mut self, _: std::fs::File) -> io::Result<()> {
        Ok(())
    }
    fn open_member(&mut self, set: &OpenSet, name: &str) -> io::Result<std::fs::File> {
        self.dir.open_member(set, name)
    }
    fn reread(&mut self, set: &OpenSet, name: &str) -> io::Result<std::fs::File> {
        self.dir.open_member(set, name)
    }
    fn close_set(&mut self, _: OpenSet) -> io::Result<()> {
        Ok(())
    }
}

/// The drive STICK of [`PLACE`], mounted as 7 (`testsupport::plug_into`).
struct Stick<'s> {
    steps: &'s Steps,
    bench: &'s Bench,
    /// What was there at the open before; read only while no fault is planned.
    before: RefCell<Option<Tree>>,
}

impl DriveSource for Stick<'_> {
    fn open(&self, _: &str) -> io::Result<OpenDrive> {
        let is_first_run = self.steps.fault.is_none();
        let now = is_first_run.then(|| self.bench.tree());
        let is_other = self.before.replace(now) != *self.before.borrow();
        match self.steps.next(Step::Open(is_other)) {
            Some(Fault::Dies) => die(),
            Some(_) => self.steps.is_pulled.set(true),
            None => {}
        }
        if self.steps.is_pulled.get() {
            return Err(io::ErrorKind::NotFound.into());
        }
        Ok(OpenDrive {
            root: Dir::open(&self.bench.media.join("STICK"))?,
            mount: 7,
            read_only: false,
            disk: crate::locations::tests::DISK,
        })
    }
    fn space(&self, _: &OpenDrive) -> io::Result<Space> {
        Ok(Space {
            size: u64::MAX,
            free: u64::MAX,
            block: 4096,
        })
    }
    fn flush(&self, _: &Dir, _: &BTreeSet<&str>) -> io::Result<()> {
        self.steps.take(Step::Folder, || Ok(()))
    }
}

/// The set folders and their files, by `<console or drive>/<system>/<set>[/<file>]`.
type Tree = BTreeMap<String, Option<Vec<u8>>>;

/// The running service.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
struct Service {
    /// The index in memory.
    index: String,
    is_sure: bool,
    /// The console's planned sets wait for a look (`Shared::settle_inside_later`).
    is_left: bool,
    is_attached: bool,
    /// A look was asked for, or the one before says that another may do what it could not.
    is_look_due: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
struct State {
    tree: Tree,
    now: Texts,
    lasting: Texts,
    /// `None`: it died.
    service: Option<Service>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
enum Act {
    ToDrive,
    ToConsole,
    Nes,
    Psx,
    Delete,
    Import,
    /// An index write that changes no game.
    Write,
    Look,
    Restart,
    PowerCut,
}

const ACTS: [Act; 10] = [
    Act::ToDrive,
    Act::ToConsole,
    Act::Nes,
    Act::Psx,
    Act::Delete,
    Act::Import,
    Act::Write,
    Act::Look,
    Act::Restart,
    Act::PowerCut,
];

/// The folders of one thread.
struct Bench {
    _dir: tempfile::TempDir,
    console: PathBuf,
    media: PathBuf,
    home: PathBuf,
    /// The art folder, which stays empty.
    art: PathBuf,
    /// The set folders there are.
    has: RefCell<Tree>,
}

/// An import of `game`.
fn import_of(
    (n, file, bytes): (u8, &str, &[u8]),
    shared: &Shared,
    fs: &mut Console<'_>,
    store: &mut Memory<'_>,
) {
    let mut stage = FakeStage::default();
    let staged = stage.entry(0, &[(file, bytes)]);
    let mut job = Job {
        journal: &|_| (),
        fs,
        staging: &mut stage,
        store,
        helper_uid: HELPER,
        free_bytes: &|| Ok(u64::MAX),
        random: &mut || Ok([n; ENTRY_ID_BYTES]),
        index_cap: crate::index::MAX_INDEX,
        added: ADDED,
        wanted: &Wanted::Every,
    };
    let _ = import(shared, &mut job, &[staged]);
}

/// The collection's systems, read once.
fn the_systems() -> &'static Systems {
    static SYSTEMS: OnceLock<Systems> = OnceLock::new();
    SYSTEMS.get_or_init(systems)
}

fn index_of(text: &str) -> Index {
    let (index, left_out) = Index::parse(text, the_systems()).unwrap();
    assert!(left_out.is_empty(), "{left_out:?}");
    index
}

impl Bench {
    fn new() -> Bench {
        let dir = tempfile::tempdir().unwrap();
        let [console, media, art] = ["console", "media", "art"].map(|d| dir.path().join(d));
        let home = media.join("STICK").join(HOME);
        for dir in [&console, &home, &art] {
            std::fs::create_dir_all(dir).unwrap();
        }
        std::fs::write(home.join(MARKER), marker_text(PLACE)).unwrap();
        Bench {
            _dir: dir,
            console,
            media,
            home,
            art,
            has: RefCell::default(),
        }
    }

    fn tree(&self) -> Tree {
        let below = |dir: &Path| -> Vec<(String, PathBuf)> {
            let all = std::fs::read_dir(dir).unwrap().map(|e| e.unwrap());
            all.map(|e| (e.file_name().into_string().unwrap(), e.path()))
                .collect()
        };
        let mut tree = Tree::new();
        for (at, root) in [("console", &self.console), ("drive", &self.home)] {
            for (system, dir) in below(root) {
                if system == MARKER {
                    continue;
                }
                for (set, dir) in below(&dir) {
                    for (file, path) in below(&dir) {
                        let bytes = std::fs::read(path).unwrap();
                        tree.insert(format!("{at}/{system}/{set}/{file}"), Some(bytes));
                    }
                    tree.insert(format!("{at}/{system}/{set}"), None);
                }
            }
        }
        tree
    }

    fn put(&self, tree: &Tree) {
        let has = self.has.replace(tree.clone());
        if has == *tree {
            return;
        }
        let path = |rel: &str| match rel.split_once('/').unwrap() {
            ("console", rel) => self.console.join(rel),
            (_, rel) => self.home.join(rel),
        };
        for (rel, _) in has.iter().filter(|(_, file)| file.is_none()) {
            std::fs::remove_dir_all(path(rel)).unwrap();
        }
        // A folder sorts before its files.
        for (rel, file) in tree {
            match file {
                None => std::fs::create_dir_all(path(rel)).unwrap(),
                Some(bytes) => std::fs::write(path(rel), bytes).unwrap(),
            }
        }
    }

    fn console<'s>(&self, steps: &'s Steps) -> Console<'s> {
        Console {
            steps,
            root: self.console.clone(),
            dir: CollectionDir::open(&self.console).unwrap(),
        }
    }

    /// The service that runs as `of` says, and how often it asked for a look.
    fn service(&self, of: &Service) -> (Shared, Arc<AtomicUsize>) {
        let shared = Shared::new(Collection::new(
            the_systems().clone(),
            Ok(index_of(&of.index)),
        ));
        if !of.is_sure {
            shared.doubt_index();
        }
        if of.is_left {
            shared.settle_inside_later();
        }
        if of.is_attached {
            plug_into(&shared);
        }
        let asked = Arc::new(AtomicUsize::new(0));
        let asks = Arc::clone(&asked);
        shared.on_look(Box::new(move || {
            asks.fetch_add(1, Ordering::SeqCst);
        }));
        (shared, asked)
    }

    /// What `act` makes of `from`, and its steps; `None` when it is nothing to do there.
    fn run(
        &self,
        from: &State,
        act: Act,
        fault: Option<(usize, Fault)>,
    ) -> Option<(State, Vec<Step>)> {
        let is_start = matches!(act, Act::Restart | Act::PowerCut);
        let game = id(GAME.0);
        match &from.service {
            None if !is_start => return None,
            None => {}
            Some(service) => {
                let index = index_of(&service.index);
                let entry = index.get(&game);
                let is_at = |place| entry.is_some_and(|e| e.place() == place);
                let is_filed = |system: &str| entry.is_some_and(|e| e.system != system);
                let has_work = match act {
                    Act::ToDrive => is_at(None),
                    Act::ToConsole => is_at(Some(PLACE)),
                    Act::Nes => is_filed("nes"),
                    Act::Psx => is_filed("psx"),
                    Act::Delete => entry.is_some(),
                    Act::Import => !from.names(&id(OTHER.0)),
                    Act::PowerCut => from.now != from.lasting,
                    Act::Write | Act::Look | Act::Restart => true,
                };
                if !has_work {
                    return None;
                }
            }
        }
        self.put(&from.tree);
        let steps = Steps {
            fault,
            ..Steps::default()
        };
        let mut fs = self.console(&steps);
        let mut store = Memory {
            steps: &steps,
            now: match act {
                Act::PowerCut => from.lasting.clone(),
                _ => from.now.clone(),
            },
            lasting: from.lasting.clone(),
        };
        let stick = Stick {
            steps: &steps,
            bench: self,
            before: RefCell::default(),
        };
        let ended = catch_unwind(AssertUnwindSafe(|| match &from.service {
            Some(service) if !is_start => self.change(act, service, &mut fs, &mut store, &stick),
            _ => {
                let index = index_of(&store.now.index);
                let swept = sweep(&mut fs, &mut store, Some(&index));
                Service {
                    index: index.to_json(),
                    is_sure: !swept.in_doubt,
                    is_left: swept.again,
                    is_attached: false,
                    // Devices1 lists the volumes.
                    is_look_due: true,
                }
            }
        }));
        let service = match ended {
            Ok(service) => Some(service),
            Err(why) if why.is::<Died>() => None,
            Err(why) => resume_unwind(why),
        };
        let (now, lasting) = (store.now, store.lasting);
        let tree = self.tree();
        self.has.replace(tree.clone());
        let mut to = State {
            tree,
            now,
            lasting,
            service,
        };
        to.forget_other();
        to.forget_name();
        Some((to.mirrored(), steps.taken.take()))
    }

    /// `act`, a change of the running service.
    fn change(
        &self,
        act: Act,
        of: &Service,
        fs: &mut Console<'_>,
        store: &mut Memory<'_>,
        stick: &Stick<'_>,
    ) -> Service {
        let (shared, asked) = self.service(of);
        let art = crate::art::tests::store_in(&self.art);
        let ids = [id(GAME.0)];
        let mut is_look_due = of.is_look_due;
        match act {
            Act::ToDrive | Act::ToConsole => {
                let entry = index_of(&of.index).get(&ids[0]).unwrap().clone();
                let to = (act == Act::ToDrive).then_some(PLACE);
                let job = Move {
                    shared: &shared,
                    fs,
                    drives: stick,
                    store,
                    control: &Control::default(),
                    free_bytes: &|| Ok(u64::MAX),
                    tell: &|_| (),
                    limits: Limits {
                        poll: Duration::from_millis(1),
                        ..Limits::SERVICE
                    },
                };
                relocate(job, vec![entry], to);
            }
            Act::Nes | Act::Psx => {
                let system = if act == Act::Nes { "nes" } else { "psx" };
                let _ = set_system(&shared, &art, fs, stick, store, &ids, system);
            }
            Act::Delete => {
                let _ = delete(&shared, fs, stick, store, &art, &ids);
            }
            Act::Import => {
                import_of(OTHER, &shared, fs, store);
            }
            Act::Write => {
                let index = index_of(&of.index);
                let mut place = index.places()[0].clone();
                place.name = if place.name == NAMES.0 {
                    NAMES.1
                } else {
                    NAMES.0
                }
                .to_owned();
                let change = Change {
                    place: Some(PlaceChange::Put(place)),
                    ..Change::default()
                };
                let _: IndexWrite = shared.write(change, store);
            }
            Act::Look => {
                let volumes = [volume("sdb1", PLACE_UUID, "STICK")];
                shared
                    .change_presence(|p| p.see(&volumes, Path::new(MEDIA)))
                    .unwrap();
                // As `locations::run` does it.
                let is_left = settle_left(&shared, fs, store);
                is_look_due = look(&shared, stick, store, &|_| ()) || is_left;
            }
            Act::Restart | Act::PowerCut => unreachable!(),
        }
        let is_pulled = stick.steps.is_pulled.get();
        let c = shared.read().unwrap();
        Service {
            index: c.index().unwrap().to_json(),
            is_sure: shared.index_is_sure(),
            is_left: shared.take_left_inside(),
            is_attached: !is_pulled && c.presence().at(PLACE).is_some(),
            // A drive that comes back is looked at.
            is_look_due: is_look_due || is_pulled || asked.load(Ordering::SeqCst) > 0,
        }
    }
}

impl State {
    /// The game was imported, and nothing went wrong.
    fn first() -> State {
        let place = crate::index::tests::place_json(PLACE, "STICK", PLACE_UUID);
        let texts = Texts {
            index: crate::index::tests::doc_with(&[place], &[]),
            plan: pending_text(&[]),
        };
        let mut service = Service {
            index: texts.index.clone(),
            is_sure: true,
            is_left: false,
            is_attached: true,
            is_look_due: false,
        };
        let (bench, steps) = (Bench::new(), Steps::default());
        let mut store = Memory {
            steps: &steps,
            now: texts.clone(),
            lasting: texts,
        };
        let (shared, _) = bench.service(&service);
        import_of(GAME, &shared, &mut bench.console(&steps), &mut store);
        service.index = store.now.index.clone();
        State {
            tree: bench.tree(),
            now: store.now,
            lasting: store.lasting,
            service: Some(service),
        }
    }

    /// Every version of the index there is.
    fn indexes(&self) -> impl Iterator<Item = &String> {
        let running = self.service.iter().map(|s| &s.index);
        [&self.now.index, &self.lasting.index]
            .into_iter()
            .chain(running)
    }

    /// Whether anything is left of the game `id`.
    fn names(&self, id: &str) -> bool {
        self.tree.keys().any(|path| path.contains(id))
            || self.indexes().any(|index| index.contains(id))
            || [&self.now, &self.lasting]
                .iter()
                .any(|t| t.plan.contains(id))
    }

    /// Some version of the index does not have the game.
    fn lacks_game(&self) -> bool {
        self.indexes().any(|index| !index.contains(&id(GAME.0)))
    }

    /// The other game is in, whole, and no plan names it: it leaves the states, so that another import can come.
    fn forget_other(&mut self) {
        let other = id(OTHER.0);
        let is_in = self.indexes().all(|index| index.contains(&other));
        let plans = [&self.now.plan, &self.lasting.plan];
        if !is_in || plans.iter().any(|plan| plan.contains(&other)) || !self.has_whole(OTHER) {
            return;
        }
        self.tree.retain(|path, _| !path.contains(&other));
        let texts = [&mut self.now.index, &mut self.lasting.index];
        let running = self.service.iter_mut().map(|s| &mut s.index);
        for index in texts.into_iter().chain(running) {
            let change = Change {
                removed: vec![other.clone()],
                ..Change::default()
            };
            *index = index_of(index).with_change(change).to_json();
        }
    }

    /// Every version of the index has the name that was written last: it is the first again, so that the names do
    /// not double the states.
    fn forget_name(&mut self) {
        let is = |name: &str| format!("\"name\":\"{name}\"");
        if self.indexes().all(|index| index.contains(&is(NAMES.1))) {
            let running = self.service.iter_mut().map(|s| &mut s.index);
            for index in [&mut self.now.index, &mut self.lasting.index]
                .into_iter()
                .chain(running)
            {
                *index = index.replace(&is(NAMES.1), &is(NAMES.0));
            }
        }
    }

    /// The same with the two systems in each other's place, when that is the lesser one: the code knows no
    /// difference, so one of the two is enough.
    fn mirrored(self) -> State {
        let swap = |text: &str, [a, b]: [&str; 2]| {
            let parts = text.split(a).map(|part| part.replace(b, a));
            parts.collect::<Vec<_>>().join(b)
        };
        let text = |text: &String| swap(text, ["\"nes\"", "\"psx\""]);
        // The index has its entries by system.
        let index = |json: &String| index_of(&text(json)).to_json();
        let texts = |t: &Texts| Texts {
            index: index(&t.index),
            plan: text(&t.plan),
        };
        let path =
            |(path, file): (&String, &Option<_>)| (swap(path, ["/nes/", "/psx/"]), file.clone());
        let mirror = State {
            tree: self.tree.iter().map(path).collect(),
            now: texts(&self.now),
            lasting: texts(&self.lasting),
            service: self.service.as_ref().map(|s| Service {
                index: index(&s.index),
                ..s.clone()
            }),
        };
        match mirror < self {
            true => mirror,
            false => self,
        }
    }

    /// The one thing there is of `game` is a whole copy where the index file has it; nothing when it does not.
    fn has_whole(&self, (n, file, bytes): (u8, &str, &[u8])) -> bool {
        let id = id(n);
        let index = index_of(&self.now.index);
        let want: Tree = index
            .get(&id)
            .map(|e| {
                let at = e.place().map_or("console", |_| "drive");
                let set = format!("{at}/{}/{id}", layout::folder_of(&e.system));
                [(format!("{set}/{file}"), Some(bytes.to_vec())), (set, None)]
            })
            .into_iter()
            .flatten()
            .collect();
        let of = |path: &&String| path.contains(&id);
        self.tree.keys().filter(of).eq(want.keys())
            && want.iter().all(|(path, is)| self.tree[path] == *is)
    }

    fn is_whole(&self) -> Result<(), String> {
        let service = self.service.as_ref().ok_or("it died")?;
        let checks = [
            (self.has_whole(GAME), "not one whole copy of the game"),
            (self.has_whole(OTHER), "not one whole copy of the other"),
            (
                parse_pending(&self.now.plan)?.is_empty(),
                "something stays planned",
            ),
            (service.index == self.now.index, "memory and file differ"),
            (service.is_sure, "the index is not sure"),
        ];
        match checks.iter().find(|(holds, _)| !holds) {
            None => Ok(()),
            Some((_, why)) => Err(format!("{why}: {self:#?}")),
        }
    }
}

/// A state that was reached, first from the one of this number, and by what; in it nes and psx may have changed
/// places ([`State::mirrored`]).
struct Reached {
    state: State,
    from: usize,
    by: String,
    /// The states that the acts lead to from here when nothing goes wrong.
    next: HashMap<Act, usize>,
}

/// What was done to reach the state `at`.
fn way_to(states: &[Reached], mut at: usize) -> String {
    let mut way = Vec::new();
    while at != 0 {
        way.push(states[at].by.as_str());
        at = states[at].from;
    }
    way.reverse();
    way.join("\n  ")
}

/// The module's claim for the state `at`: each way it can go on without another fault.
fn check(states: &[Reached], at: usize) -> Result<(), String> {
    let Reached { state, next, .. } = &states[at];
    let mut ends = vec![("restarted", next[&Act::Restart])];
    ends.extend(next.get(&Act::PowerCut).map(|n| ("after a power cut", *n)));
    match &state.service {
        Some(service) if !service.is_sure => ends.push(("sure again", next[&Act::Write])),
        Some(_) => ends.push(("as it runs", at)),
        None => {}
    }
    for (how, mut end) in ends {
        // As often as `locations::RETRY_AFTER` has it, and once.
        for _ in 0..4 {
            if states[end]
                .state
                .service
                .as_ref()
                .is_some_and(|s| s.is_look_due)
            {
                end = states[end].next[&Act::Look];
            }
        }
        let whole = states[end].state.is_whole();
        whole.map_err(|why| format!("{how}: {why}"))?;
    }
    Ok(())
}

/// `work` for each of `items`, on every bench at once; in the order of the items.
fn on_all<T: Sync, R: Send>(
    benches: &mut [Bench],
    items: &[T],
    work: impl Fn(&Bench, &T) -> R + Sync,
) -> Vec<R> {
    let next = AtomicUsize::new(0);
    let done = Mutex::new(Vec::new());
    std::thread::scope(|threads| {
        for bench in benches {
            let (next, done, work) = (&next, &done, &work);
            threads.spawn(move || loop {
                let n = next.fetch_add(1, Ordering::SeqCst);
                let Some(item) = items.get(n) else { return };
                let result = work(bench, item);
                done.lock().unwrap().push((n, result));
            });
        }
    });
    let mut done = done.into_inner().unwrap();
    done.sort_by_key(|(n, _)| *n);
    done.into_iter().map(|(_, result)| result).collect()
}

#[test]
fn one_whole_copy_stays_after_any_two_faults() {
    const FAULTS: usize = 2;
    let threads = std::thread::available_parallelism().map_or(4, |n| n.get());
    let mut benches: Vec<Bench> = (0..threads.min(8)).map(|_| Bench::new()).collect();
    let first = State::first();
    let mut known: HashMap<State, usize> = HashMap::from([(first.clone(), 0)]);
    let mut states = vec![Reached {
        state: first,
        from: 0,
        by: String::new(),
        next: HashMap::new(),
    }];
    // The states that were reached with this many faults and no fewer, and not gone on from.
    let mut reached = vec![0];
    for faults in 0..=FAULTS {
        let mut with_one_more: Vec<usize> = Vec::new();
        while !reached.is_empty() {
            let mut work: Vec<(usize, Act)> = Vec::new();
            for from in std::mem::take(&mut reached) {
                work.extend(ACTS.map(|act| (from, act)));
            }
            let went = on_all(&mut benches, &work, |bench, (from, act)| {
                let from = &states[*from].state;
                let Some((to, steps)) = bench.run(from, *act, None) else {
                    return Vec::new();
                };
                let mut went = vec![(None, to)];
                let steps = if faults < FAULTS { steps } else { Vec::new() };
                for (at, step) in (1..).zip(steps) {
                    for how in step.faults() {
                        let (to, _) = bench.run(from, *act, Some((at, *how))).unwrap();
                        went.push((Some(format!("step {at} ({step:?}) {how:?}")), to));
                    }
                }
                went
            });
            let mut again = Vec::new();
            for ((from, act), went) in work.into_iter().zip(went) {
                let had_game = !states[from].state.lacks_game();
                for (fault, to) in went {
                    let is_lost = had_game && to.lacks_game() && act != Act::Delete;
                    assert!(
                        !is_lost,
                        "the index lost the game: {}\n  {act:?} {fault:?}",
                        way_to(&states, from)
                    );
                    let new = states.len();
                    let to = *known.entry(to).or_insert_with_key(|state| {
                        let by = fault.as_ref().map_or("", String::as_str);
                        states.push(Reached {
                            state: state.clone(),
                            from,
                            by: format!("{act:?} {by}"),
                            next: HashMap::new(),
                        });
                        new
                    });
                    if to == new {
                        let list = match fault {
                            Some(_) => &mut with_one_more,
                            None => &mut again,
                        };
                        list.push(new);
                    }
                    if fault.is_none() {
                        states[from].next.insert(act, to);
                    }
                }
            }
            reached = again;
        }
        reached = with_one_more;
    }
    assert!(
        states.len() > 1000,
        "only {} states: the acts do nothing",
        states.len()
    );
    for at in 0..states.len() {
        if let Err(why) = check(&states, at) {
            panic!("{}\n{why}", way_to(&states, at));
        }
    }
}
