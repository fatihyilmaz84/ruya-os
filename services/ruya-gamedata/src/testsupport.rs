//! The mover's fakes around a real collection and state folder (`World`), shared with the tests of
//! the mover, Delete and FixMatch (`manage.rs`), the identification and the bus (RUY-1809: moved out
//! of `mover.rs`).

use std::collections::BTreeMap;
use std::io;
use std::path::{Path, PathBuf};

use crate::collection::{Collection, Shared};
use crate::fsio::{
    CollectionDir, CollectionFs, OpenSet, StagedStat, Staging, StateDir, StateStore,
};
use crate::index::{Index, MAX_INDEX};
use crate::mover::{copy_hashing, import, Job, Moved, Outcome, StagedEntry, StagedMember};
use crate::pending::{parse_pending, sweep, PendingSet, Swept};
use crate::status::Status;
use ruya_ids::ENTRY_ID_BYTES;
use ruya_romimport_wire::wire::Wanted;
use ruya_systems::Systems;

/// ruya-romimport's uid in these tests.
pub(crate) const HELPER: u32 = 977;
/// The clock of the jobs in these tests: every entry they add has it as `added`.
pub(crate) const ADDED: u64 = 1_764_460_800;

pub(crate) fn systems() -> Systems {
    // The image's disc images (ADR-048 A16 point 3): a loose `.bin` is a game only through its
    // bytes (A20), and no system here signs one; a CHD container needs a system ([`chd`]).
    Systems::parse(
        "disc_images = [\"bin\", \"iso\", \"img\", \"chd\"]\n\
         [[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\nextensions = [\"nes\"]\n\
         [[system]]\nid = \"psx\"\nname = \"P\"\nlibretro = \"L\"\n",
    )
    .unwrap()
}

/// A CHD container's bytes (`ruya_systems::CHD_MAGIC`, then `tag`): a loose `.chd` of them is a
/// game that needs a system, whatever the table signs (ADR-048 A20 point 3), where a loose `.bin`
/// or `.iso` of no signature is not a game.
pub(crate) fn chd(tag: &[u8]) -> Vec<u8> {
    let mut bytes = ruya_systems::CHD_MAGIC.to_vec();
    bytes.extend_from_slice(tag);
    bytes
}

pub(crate) fn sha1_of(bytes: &[u8]) -> String {
    let mut sink = Vec::new();
    copy_hashing(&mut &bytes[..], &mut sink, bytes.len() as u64, 0)
        .unwrap()
        .1
}

/// The staged files of one job, in memory: number -> bytes and what fstat says.
#[derive(Default)]
pub(crate) struct FakeStage {
    pub(crate) files: BTreeMap<u32, (Vec<u8>, StagedStat)>,
    pub(crate) removed: Vec<u32>,
    /// The opens of each staged file.
    pub(crate) opens: BTreeMap<u32, usize>,
    /// The bytes a staged file holds after its first open: somebody rewrote it between the mover's
    /// decision and its copy (ADR-048 A18 point 6).
    pub(crate) rewritten: BTreeMap<u32, Vec<u8>>,
    next: u32,
}

impl FakeStage {
    /// Stage `bytes` as the helper does; the member it describes.
    pub(crate) fn put(&mut self, name: &str, bytes: &[u8]) -> StagedMember {
        self.next += 1;
        let stat = StagedStat {
            regular: true,
            links: 1,
            uid: HELPER,
            size: bytes.len() as u64,
        };
        self.files.insert(self.next, (bytes.to_vec(), stat));
        StagedMember {
            staged: self.next,
            name: name.to_owned(),
            size: bytes.len() as u64,
            sha1: sha1_of(bytes),
        }
    }

    /// A staged entry of one disc (a test of an m3u sets its own count), loose on the drive.
    pub(crate) fn entry(&mut self, primary: usize, members: &[(&str, &[u8])]) -> StagedEntry {
        StagedEntry {
            path: members[0].0.to_owned(),
            inner: String::new(),
            primary,
            boot: primary,
            boot_at: 0,
            discs: 1,
            members: members.iter().map(|(n, b)| self.put(n, b)).collect(),
        }
    }

    /// A staged entry of one file, unpacked from an archive.
    pub(crate) fn packed(&mut self, name: &str, bytes: &[u8]) -> StagedEntry {
        StagedEntry {
            path: "roms/Pack.zip".into(),
            inner: name.to_owned(),
            ..self.entry(0, &[(name, bytes)])
        }
    }
}

impl Staging for FakeStage {
    type File = io::Cursor<Vec<u8>>;
    fn open(&mut self, staged: u32) -> io::Result<(io::Cursor<Vec<u8>>, StagedStat)> {
        let (bytes, stat) = self
            .files
            .get(&staged)
            .cloned()
            .ok_or_else(|| io::Error::from(io::ErrorKind::NotFound))?;
        *self.opens.entry(staged).or_default() += 1;
        if let Some(later) = self.rewritten.remove(&staged) {
            if let Some(file) = self.files.get_mut(&staged) {
                file.0 = later;
            }
        }
        Ok((io::Cursor::new(bytes), stat))
    }
    fn remove(&mut self, staged: u32) -> io::Result<()> {
        self.files.remove(&staged);
        self.removed.push(staged);
        Ok(())
    }
}

/// What can go wrong around the real collection folder: a create that fails, or a panic (the
/// process dies) at the n-th member create, a cleanup that cannot remove; a panic at the n-th
/// set removal (a Delete), before or after a set's move (a FixMatch), a move that fails (once).
pub(crate) struct Faulty {
    inner: CollectionDir,
    creates: usize,
    pub(crate) fail_at: Option<usize>,
    pub(crate) die_at: Option<usize>,
    pub(crate) cleanup_fails: bool,
    removes: usize,
    pub(crate) die_at_remove: Option<usize>,
    pub(crate) die_before_move: bool,
    pub(crate) die_after_move: bool,
    pub(crate) move_fails: bool,
    moves: usize,
    fail_move_at: Option<usize>,
}

impl Faulty {
    fn new(root: &Path) -> Faulty {
        Faulty {
            inner: CollectionDir::open(root).unwrap(),
            creates: 0,
            fail_at: None,
            die_at: None,
            cleanup_fails: false,
            removes: 0,
            die_at_remove: None,
            die_before_move: false,
            die_after_move: false,
            move_fails: false,
            moves: 0,
            fail_move_at: None,
        }
    }

    /// The n-th move from now fails (1: the next), and only that one.
    pub(crate) fn fail_next_move(&mut self, n: usize) {
        self.fail_move_at = Some(self.moves + n);
    }

    /// The process dies at the n-th set removal from now (1: the next).
    pub(crate) fn die_at_next_remove(&mut self, n: usize) {
        self.die_at_remove = Some(self.removes + n);
    }
}

impl CollectionFs for Faulty {
    type Set = OpenSet;
    type File = std::fs::File;
    type Member = std::fs::File;
    fn start_set(&mut self, dir: &str, id: &str) -> io::Result<OpenSet> {
        self.inner.start_set(dir, id)
    }
    fn create(&mut self, set: &OpenSet, name: &str) -> io::Result<std::fs::File> {
        self.creates += 1;
        if self.die_at == Some(self.creates) {
            panic!("the process dies at member {}", self.creates);
        }
        if self.fail_at == Some(self.creates) {
            return Err(io::Error::other("disk error"));
        }
        self.inner.create(set, name)
    }
    fn finish(&mut self, file: std::fs::File) -> io::Result<()> {
        self.inner.finish(file)
    }
    fn open_member(&mut self, set: &OpenSet, name: &str) -> io::Result<std::fs::File> {
        self.inner.open_member(set, name)
    }
    fn commit_set(&mut self, set: OpenSet, dir: &str, id: &str) -> io::Result<()> {
        self.inner.commit_set(set, dir, id)
    }
    fn remove_set(&mut self, dir: &str, name: &str) -> io::Result<()> {
        self.removes += 1;
        if self.die_at_remove == Some(self.removes) {
            panic!("the process dies at set removal {}", self.removes);
        }
        if self.cleanup_fails {
            return Err(io::Error::other("cannot remove"));
        }
        self.inner.remove_set(dir, name)
    }
    fn move_set(&mut self, from: &str, to: &str, id: &str) -> io::Result<()> {
        if self.die_before_move {
            panic!("the process dies before the move");
        }
        self.moves += 1;
        if self.move_fails || self.fail_move_at == Some(self.moves) {
            // Once: the take-back after it renames.
            self.move_fails = false;
            return Err(io::Error::other("cannot rename"));
        }
        self.inner.move_set(from, to, id)?;
        if self.die_after_move {
            panic!("the process dies after the move");
        }
        Ok(())
    }
}

/// The state folder, with an index write that fails or kills the process, and a pending write
/// that kills it.
pub(crate) struct Store {
    inner: StateDir,
    pub(crate) index_fails: bool,
    pub(crate) index_dies: bool,
    /// The index is written, then its flush reports an error.
    pub(crate) index_flush_fails: bool,
    /// Reading the index back fails too.
    pub(crate) index_unreadable: bool,
    /// Every text pending.json was to get, in order (the write the process dies at included).
    pub(crate) pending_writes: Vec<String>,
    /// The process dies at the n-th write of pending.json (before it is written).
    pub(crate) pending_dies_at: Option<usize>,
}

impl Store {
    /// The process dies at the n-th write of pending.json from now (1: the next).
    pub(crate) fn die_at_next_pending_write(&mut self, n: usize) {
        self.pending_dies_at = Some(self.pending_writes.len() + n);
    }
}

impl StateStore for Store {
    fn write_index(&mut self, text: &str) -> io::Result<()> {
        if self.index_dies {
            panic!("the process dies before the index is written");
        }
        if self.index_fails {
            return Err(io::Error::other("read-only"));
        }
        self.inner.write_index(text)?;
        if self.index_flush_fails {
            return Err(io::Error::other("fsync of the folder failed"));
        }
        Ok(())
    }
    fn read_index(&self) -> io::Result<Option<String>> {
        if self.index_unreadable {
            return Err(io::Error::other("I/O error"));
        }
        self.inner.read_index()
    }
    fn write_pending(&mut self, text: &str) -> io::Result<()> {
        self.pending_writes.push(text.to_owned());
        if self.pending_dies_at == Some(self.pending_writes.len()) {
            panic!(
                "the process dies at pending write {}",
                self.pending_writes.len()
            );
        }
        self.inner.write_pending(text)
    }
    fn read_pending(&self) -> io::Result<Option<String>> {
        self.inner.read_pending()
    }
}

/// The image's systems table (`ruya_systems::IMAGE_SYSTEMS`): its rows sign disc images, an xiso
/// whose root holds `default.xbe` as `xbox`, `default.xex` as `xbox360`.
pub(crate) fn image_systems() -> Systems {
    Systems::parse(ruya_systems::IMAGE_SYSTEMS).unwrap()
}

/// A collection folder, a state folder and the service's collection over them.
pub(crate) struct World {
    /// The collection's systems: a reread and a restart read with them too.
    systems: Systems,
    pub(crate) coll: tempfile::TempDir,
    pub(crate) state: tempfile::TempDir,
    pub(crate) collection: std::sync::Arc<Shared>,
    pub(crate) stage: FakeStage,
    pub(crate) fs: Faulty,
    pub(crate) store: Store,
    pub(crate) free: u64,
    pub(crate) draws: Vec<[u8; ENTRY_ID_BYTES]>,
    pub(crate) index_cap: u64,
    /// The import's groups (`Wanted::Every` unless a test chooses).
    pub(crate) wanted: Wanted,
    /// The box art folder and its store (Delete's and FixMatch's removals, `manage.rs`).
    pub(crate) art_dir: tempfile::TempDir,
    pub(crate) art: std::sync::Arc<crate::art::ArtStore>,
    /// The jobs' journal lines.
    pub(crate) journal: std::sync::Mutex<Vec<String>>,
}

impl World {
    pub(crate) fn new() -> World {
        World::with_systems(systems())
    }

    /// A world whose collection has `systems`.
    pub(crate) fn with_systems(systems: Systems) -> World {
        let coll = tempfile::tempdir().unwrap();
        let state = tempfile::tempdir().unwrap();
        let fs = Faulty::new(coll.path());
        let art_dir = tempfile::tempdir().unwrap();
        let art = std::sync::Arc::new(crate::art::tests::store_in(art_dir.path()));
        let store = Store {
            inner: StateDir::open(state.path()).unwrap(),
            index_fails: false,
            index_dies: false,
            index_flush_fails: false,
            index_unreadable: false,
            pending_writes: Vec::new(),
            pending_dies_at: None,
        };
        World {
            collection: std::sync::Arc::new(Shared::new(Collection::new(
                systems.clone(),
                Ok(Index::default()),
            ))),
            systems,
            coll,
            state,
            stage: FakeStage::default(),
            fs,
            store,
            free: u64::MAX,
            draws: Vec::new(),
            index_cap: MAX_INDEX,
            wanted: Wanted::Every,
            art_dir,
            art,
            journal: std::sync::Mutex::new(Vec::new()),
        }
    }

    pub(crate) fn run(&mut self, entries: &[StagedEntry]) -> Result<Moved, Status> {
        let free = self.free;
        let mut draws = std::mem::take(&mut self.draws).into_iter();
        let mut n = 0u8;
        let mut random = move || -> io::Result<[u8; ENTRY_ID_BYTES]> {
            n = n.wrapping_add(1);
            Ok(draws.next().unwrap_or([n; ENTRY_ID_BYTES]))
        };
        let journal = &self.journal;
        let mut job = Job {
            journal: &|line| journal.lock().unwrap().push(line.to_owned()),
            fs: &mut self.fs,
            staging: &mut self.stage,
            store: &mut self.store,
            helper_uid: HELPER,
            free_bytes: &move || Ok(free),
            random: &mut random,
            index_cap: self.index_cap,
            added: ADDED,
            wanted: &self.wanted,
        };
        import(&self.collection, &mut job, entries)
    }

    pub(crate) fn path(&self, rel: &str) -> PathBuf {
        self.coll.path().join(rel)
    }

    /// Every path below the collection folder, `/`-separated, sorted.
    pub(crate) fn tree(&self) -> Vec<String> {
        fn walk(base: &Path, at: &Path, out: &mut Vec<String>) {
            for e in std::fs::read_dir(at).unwrap() {
                let p = e.unwrap().path();
                let rel = p
                    .strip_prefix(base)
                    .unwrap()
                    .to_string_lossy()
                    .replace('\\', "/");
                out.push(rel);
                if p.is_dir() {
                    walk(base, &p, out);
                }
            }
        }
        let mut out = Vec::new();
        walk(self.coll.path(), self.coll.path(), &mut out);
        out.sort();
        out
    }

    /// The index file as a restarted service reads it.
    pub(crate) fn reread(&self) -> Index {
        Index::read(self.state.path(), &self.systems).unwrap().0
    }

    pub(crate) fn pending(&self) -> Vec<PendingSet> {
        self.store
            .read_pending()
            .unwrap()
            .map(|t| parse_pending(&t).unwrap())
            .unwrap_or_default()
    }

    /// A restart: the index read again, then the sweep.
    pub(crate) fn restart(&mut self) -> Swept {
        let (index, left_out) = Index::read(self.state.path(), &self.systems).unwrap();
        assert!(left_out.is_empty(), "{left_out:?}");
        let mut fs = CollectionDir::open(self.coll.path()).unwrap();
        let swept = sweep(&mut fs, &mut self.store, Some(&index));
        // A new process: a lock the crash poisoned is a new one, and so are the fakes.
        self.collection = std::sync::Arc::new(Shared::new(Collection::new(
            self.systems.clone(),
            Ok(index),
        )));
        self.fs = Faulty::new(self.coll.path());
        self.store.pending_dies_at = None;
        self.store.index_dies = false;
        swept
    }
}

pub(crate) fn id(n: u8) -> String {
    ruya_ids::entry_id_from([n; ENTRY_ID_BYTES])
}

pub(crate) fn ok(moved: &Moved) -> Vec<String> {
    moved
        .outcomes
        .iter()
        .map(|o| match o {
            Outcome::Filed(id) => id.clone(),
            Outcome::Refused(p) => panic!("refused: {}", p.code()),
            Outcome::Dropped => panic!("dropped as not a game"),
        })
        .collect()
}

pub(crate) fn problems(moved: &Moved) -> Vec<&'static str> {
    moved
        .outcomes
        .iter()
        .map(|o| match o {
            Outcome::Filed(_) => "ok",
            Outcome::Refused(p) => p.code(),
            Outcome::Dropped => "dropped",
        })
        .collect()
}
