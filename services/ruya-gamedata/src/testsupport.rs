//! The mover's fakes around a real collection and state folder (`World`), shared with the tests of
//! the mover, Delete and FixMatch (`manage.rs`), SetSystem (`set_system.rs`), the identification
//! and the bus (RUY-1809: moved out of `mover.rs`).

use std::collections::BTreeMap;
use std::io::{self, Write as _};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::{Path, PathBuf};

use crate::changes::ChangedIds;
use crate::collection::{Collection, Shared, Work};
use crate::fsio::{
    CollectionDir, CollectionFs, OpenSet, SetFolders, StagedStat, Staging, StateDir, StateStore,
};
use crate::index::{Index, MAX_INDEX};
use crate::layout;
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

/// What is told when the records of the entries `ids` changed.
pub(crate) fn changed(ids: &[impl AsRef<str>]) -> ChangedIds {
    ChangedIds {
        changed: ids.iter().map(|id| id.as_ref().to_owned()).collect(),
        ..ChangedIds::default()
    }
}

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
    let (_, dumps) = copy_hashing(&mut &bytes[..], &mut sink, bytes.len() as u64, &[0]).unwrap();
    dumps[0].sha1.clone()
}

/// What a reflink gives the copy, of the bytes the mover opened ([`FakeStage::shares`]).
pub(crate) type Share = fn(&[u8]) -> Vec<u8>;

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
    /// The folder shares blocks (a reflink): what the copy gets of the bytes the mover opened,
    /// `<[u8]>::to_vec` unless somebody wrote in between. `None`: a file system that cannot.
    pub(crate) shares: Option<Share>,
    /// The reflink fails with this.
    pub(crate) share_fails: Option<io::ErrorKind>,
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
    fn share(&mut self, from: &io::Cursor<Vec<u8>>, mut to: &std::fs::File) -> io::Result<bool> {
        if let Some(kind) = self.share_fails {
            return Err(kind.into());
        }
        let Some(shared) = self.shares else {
            return Ok(false);
        };
        to.write_all(&shared(from.get_ref()))?;
        Ok(true)
    }
    fn remove(&mut self, staged: u32) -> io::Result<()> {
        self.files.remove(&staged);
        self.removed.push(staged);
        Ok(())
    }
}

/// What can go wrong around the real collection folder: a create that fails, or a panic (the
/// process dies) at the n-th member create, a cleanup that cannot remove; a panic at the n-th
/// set removal (a Delete), before or after the n-th move of a set (a SetSystem) or before the flush
/// of the moves, moves and a flush that fail (once).
pub(crate) struct Faulty {
    inner: CollectionDir,
    creates: usize,
    pub(crate) fail_at: Option<usize>,
    /// What a create at `fail_at` fails with.
    pub(crate) fail_with: io::ErrorKind,
    pub(crate) die_at: Option<usize>,
    pub(crate) cleanup_fails: bool,
    /// A new set gets to its place, and then its flush fails.
    pub(crate) commit_fails: bool,
    removes: usize,
    pub(crate) die_at_remove: Option<usize>,
    /// The process dies before the n-th move (1: the first).
    pub(crate) die_before_move: Option<usize>,
    /// The process dies after the n-th move.
    pub(crate) die_after_move: Option<usize>,
    pub(crate) die_at_flush: bool,
    /// How often moves were to be flushed.
    pub(crate) flushes: usize,
    /// How often a member of the collection was opened.
    pub(crate) opens: usize,
    fail_flushes_at: Vec<usize>,
    moves: usize,
    fail_moves_at: Vec<usize>,
}

impl Faulty {
    pub(crate) fn new(root: &Path) -> Faulty {
        Faulty {
            inner: CollectionDir::open(root).unwrap(),
            creates: 0,
            fail_at: None,
            fail_with: io::ErrorKind::Other,
            die_at: None,
            cleanup_fails: false,
            commit_fails: false,
            removes: 0,
            die_at_remove: None,
            die_before_move: None,
            die_after_move: None,
            die_at_flush: false,
            flushes: 0,
            opens: 0,
            fail_flushes_at: Vec::new(),
            moves: 0,
            fail_moves_at: Vec::new(),
        }
    }

    /// The n-th move from now fails (1: the next), and only that one.
    pub(crate) fn fail_next_move(&mut self, n: usize) {
        self.fail_moves_at.push(self.moves + n);
    }

    /// The n-th flush of moves from now fails (1: the next), and only that one.
    pub(crate) fn fail_next_flush(&mut self, n: usize) {
        self.fail_flushes_at.push(self.flushes + n);
    }

    /// The process dies at the n-th member made from now (1: the next).
    pub(crate) fn die_at_next_create(&mut self, n: usize) {
        self.die_at = Some(self.creates + n);
    }

    /// The n-th member made from now fails with `kind` (1: the next).
    pub(crate) fn fail_at_next_create(&mut self, n: usize, kind: io::ErrorKind) {
        self.fail_at = Some(self.creates + n);
        self.fail_with = kind;
    }

    /// The process dies at the n-th set removal from now (1: the next).
    pub(crate) fn die_at_next_remove(&mut self, n: usize) {
        self.die_at_remove = Some(self.removes + n);
    }
}

impl CollectionFs for Faulty {
    type Set = OpenSet;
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
            return Err(self.fail_with.into());
        }
        self.inner.create(set, name)
    }
    fn finish(&mut self, file: std::fs::File) -> io::Result<()> {
        self.inner.finish(file)
    }
    fn open_member(&mut self, set: &OpenSet, name: &str) -> io::Result<std::fs::File> {
        self.opens += 1;
        self.inner.open_member(set, name)
    }
    fn reread(&mut self, set: &OpenSet, name: &str) -> io::Result<std::fs::File> {
        self.inner.reread(set, name)
    }
    fn close_set(&mut self, set: OpenSet) -> io::Result<()> {
        self.inner.close_set(set)
    }
    fn commit_set(&mut self, set: OpenSet, dir: &str, id: &str) -> io::Result<()> {
        self.inner.commit_set(set, dir, id)?;
        match self.commit_fails {
            true => Err(io::Error::other("cannot flush")),
            false => Ok(()),
        }
    }
}

impl SetFolders for Faulty {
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
    fn is_there(&mut self, dir: &str, name: &str) -> io::Result<bool> {
        self.inner.is_there(dir, name)
    }
    fn open_set(&mut self, dir: &str, name: &str) -> io::Result<ruya_fs::Dir> {
        self.inner.open_set(dir, name)
    }
    fn place_set(&mut self, dir: &str, id: &str) -> io::Result<()> {
        self.moves += 1;
        if self.die_before_move == Some(self.moves) {
            panic!("the process dies before move {}", self.moves);
        }
        self.inner.place_set(dir, id)?;
        if self.die_after_move == Some(self.moves) {
            panic!("the process dies after move {}", self.moves);
        }
        Ok(())
    }
    fn move_set(&mut self, from: &str, to: &str, id: &str) -> io::Result<()> {
        self.moves += 1;
        if self.die_before_move == Some(self.moves) {
            panic!("the process dies before move {}", self.moves);
        }
        if self.fail_moves_at.contains(&self.moves) {
            return Err(io::Error::other("cannot rename"));
        }
        self.inner.move_set(from, to, id)?;
        if self.die_after_move == Some(self.moves) {
            panic!("the process dies after move {}", self.moves);
        }
        Ok(())
    }
    fn flush_moves(&mut self, dirs: &std::collections::BTreeSet<&str>) -> io::Result<()> {
        if self.die_at_flush {
            panic!("the process dies before the moves are flushed");
        }
        self.flushes += 1;
        if self.fail_flushes_at.contains(&self.flushes) {
            return Err(io::Error::other("cannot flush"));
        }
        self.inner.flush_moves(dirs)
    }
}

/// The state folder, with an index write that fails or kills the process, and a pending write
/// that kills it.
pub(crate) struct Store {
    inner: StateDir,
    pub(crate) index_fails: bool,
    /// How often index.json was to be written.
    pub(crate) index_writes: usize,
    /// Called when index.json is to be written, before it is.
    pub(crate) at_index_write: Option<Box<dyn FnMut() + Send>>,
    pub(crate) index_dies: bool,
    /// The process dies when the index is written.
    pub(crate) index_dies_after: bool,
    /// The index is written, then its flush reports an error.
    pub(crate) index_flush_fails: bool,
    /// Reading the index back fails too.
    pub(crate) index_unreadable: bool,
    /// Every text pending.json was to get, in order (the write the process dies at included).
    pub(crate) pending_writes: Vec<String>,
    /// The process dies at the n-th write of pending.json (before it is written).
    pub(crate) pending_dies_at: Option<usize>,
    /// The n-th write of pending.json fails.
    pending_fails_at: Option<usize>,
}

impl Store {
    /// The process dies at the n-th write of pending.json from now (1: the next).
    pub(crate) fn die_at_next_pending_write(&mut self, n: usize) {
        self.pending_dies_at = Some(self.pending_writes.len() + n);
    }

    /// The n-th write of pending.json from now fails (1: the next), and only that one.
    pub(crate) fn fail_at_next_pending_write(&mut self, n: usize) {
        self.pending_fails_at = Some(self.pending_writes.len() + n);
    }
}

impl StateStore for Store {
    fn write_index(&mut self, text: &str) -> io::Result<()> {
        self.index_writes += 1;
        if let Some(at) = &mut self.at_index_write {
            at();
        }
        if self.index_dies {
            panic!("the process dies before the index is written");
        }
        if self.index_fails {
            return Err(io::Error::other("read-only"));
        }
        self.inner.write_index(text)?;
        if self.index_dies_after {
            panic!("the process dies after the index is written");
        }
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
    fn flush(&mut self) -> io::Result<()> {
        if self.index_flush_fails {
            return Err(io::Error::other("fsync of the folder failed"));
        }
        self.inner.flush()
    }
    fn write_pending(&mut self, text: &str) -> io::Result<()> {
        self.pending_writes.push(text.to_owned());
        if self.pending_dies_at == Some(self.pending_writes.len()) {
            panic!(
                "the process dies at pending write {}",
                self.pending_writes.len()
            );
        }
        if self.pending_fails_at == Some(self.pending_writes.len()) {
            return Err(io::Error::other("read-only"));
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
    /// The box art folder and its store (Delete's, FixMatch's and SetSystem's removals).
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
            index_writes: 0,
            at_index_write: None,
            index_dies: false,
            index_dies_after: false,
            index_flush_fails: false,
            index_unreadable: false,
            pending_writes: Vec::new(),
            pending_dies_at: None,
            pending_fails_at: None,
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
        self.run_with_free(entries, &|| Ok(free))
    }

    /// [`Self::run`] with `free` telling the free bytes instead of the field.
    pub(crate) fn run_with_free(
        &mut self,
        entries: &[StagedEntry],
        free: &dyn Fn() -> io::Result<u64>,
    ) -> Result<Moved, Status> {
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
            free_bytes: free,
            random: &mut random,
            index_cap: self.index_cap,
            added: ADDED,
            wanted: &self.wanted,
        };
        import(&self.collection, &mut job, entries)
    }

    /// What the collection's wake is told from now on.
    pub(crate) fn woken(&self) -> std::sync::Arc<std::sync::Mutex<Vec<Work>>> {
        let woken = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let told = std::sync::Arc::clone(&woken);
        self.collection
            .on_wake(Box::new(move |work| told.lock().unwrap().push(work)));
        woken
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

    /// The service starts with the index `edit` makes.
    pub(crate) fn edit_index(&mut self, edit: impl FnOnce(&mut serde_json::Value)) {
        let text = self.store.read_index().unwrap().unwrap();
        let mut doc = serde_json::from_str(&text).unwrap();
        edit(&mut doc);
        self.store.write_index(&doc.to_string()).unwrap();
        self.restart();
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
        if swept.in_doubt {
            self.collection.doubt_index();
        }
        if swept.again {
            self.collection.settle_inside_later();
        }
        self.fs = Faulty::new(self.coll.path());
        self.store.pending_dies_at = None;
        self.store.index_dies = false;
        self.store.index_dies_after = false;
        self.art = std::sync::Arc::new(crate::art::tests::store_in(self.art_dir.path()));
        self.art.load();
        swept
    }
}

/// The media folder the volumes of [`volume`] are in.
pub(crate) const MEDIA: &str = "/run/media/ruya-shell";
/// The location of [`World::on_a_drive`], and the UUID of its drive.
pub(crate) const PLACE: &str = "00000000000000000000000000000abc";
pub(crate) const PLACE_UUID: &str = "6257-3969";

/// A second location, on another drive.
pub(crate) const PLACE2: &str = "00000000000000000000000000000abd";

/// Files by their paths.
pub(crate) type Files = BTreeMap<String, Vec<u8>>;

/// How many files and folders below `root` this process has open.
#[cfg(target_os = "linux")]
pub(crate) fn open_below(root: &Path) -> usize {
    let fds = std::fs::read_dir("/proc/self/fd").unwrap();
    fds.filter_map(|fd| std::fs::read_link(fd.ok()?.path()).ok())
        .filter(|to| to.starts_with(root))
        .count()
}

/// Every file below `root` by its path from there, `/`-separated.
pub(crate) fn files(root: &Path) -> Files {
    let mut out = Files::new();
    let mut todo = vec![root.to_owned()];
    while let Some(dir) = todo.pop() {
        for e in std::fs::read_dir(dir).unwrap() {
            let path = e.unwrap().path();
            if path.is_dir() {
                todo.push(path);
            } else {
                let rel = path.strip_prefix(root).unwrap().to_string_lossy();
                out.insert(rel.replace('\\', "/"), std::fs::read(&path).unwrap());
            }
        }
    }
    out
}

pub(crate) fn write(path: &Path, bytes: &[u8]) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, bytes).unwrap();
}

/// A mounted removable volume of Devices1 at `folder` of the media folder.
pub(crate) fn volume(id: &str, fs_uuid: &str, folder: &str) -> crate::volume::Volume {
    crate::volume::Volume {
        id: id.to_owned(),
        fs_uuid: fs_uuid.to_owned(),
        size: 0,
        label: "STICK".to_owned(),
        filesystem: "exfat".into(),
        removable: true,
        mounted: true,
        read_only: false,
        mount_point: format!("{MEDIA}/{folder}"),
    }
}

impl World {
    /// The entries `ids` are on the drive [`PLACE`], which is away: the index file says so, the
    /// service starts with it, and their folders are not in the internal collection.
    pub(crate) fn on_a_drive(&mut self, ids: &[&String]) {
        let mut doc: serde_json::Value =
            serde_json::from_str(&self.store.read_index().unwrap().unwrap()).unwrap();
        doc["locations"] =
            serde_json::json!([{"id": PLACE, "name": "STICK", "fs_uuid": PLACE_UUID}]);
        for e in doc["entries"].as_array_mut().unwrap() {
            if ids.iter().any(|id| e["id"] == id.as_str()) {
                e["location"] = PLACE.into();
                let folder = layout::folder_of(e["system"].as_str().unwrap()).to_owned();
                let set = self.path(&format!("{folder}/{}", e["id"].as_str().unwrap()));
                std::fs::remove_dir_all(set).unwrap();
            }
        }
        self.store.write_index(&doc.to_string()).unwrap();
        self.restart();
    }

    /// The drive of [`Self::on_a_drive`] is attached, with every set on it.
    pub(crate) fn plug_in(&self) {
        assert!(plug_into(&self.collection).locations);
    }
}

/// An empty collection with the location [`PLACE`], which is away.
pub(crate) fn with_a_place() -> Shared {
    let place = crate::index::Place {
        id: PLACE.to_owned(),
        name: "STICK".to_owned(),
        fs_uuid: PLACE_UUID.to_owned(),
        size: 0,
    };
    let index = Index::default().with_change(crate::index::Change {
        place: Some(crate::index::PlaceChange::Put(place)),
        ..Default::default()
    });
    Shared::new(Collection::new(systems(), Ok(index)))
}

/// The drive STICK of [`PLACE`], mounted as 7, is attached with every set on it, and nothing looked at it.
pub(crate) fn plug_into(shared: &Shared) -> crate::locations::News {
    let v = volume("sdb1", PLACE_UUID, "STICK");
    let news = shared.change_presence(|p| {
        p.see(std::slice::from_ref(&v), Path::new(MEDIA));
        let at = crate::locations::Attached {
            seen: crate::locations::Seen {
                volume: v.id.clone(),
                fs_uuid: v.fs_uuid.clone(),
                size: v.size,
                folder: "STICK".to_owned(),
            },
            mount: 7,
            read_only: false,
            disk: crate::locations::tests::DISK,
            gone: Default::default(),
            in_doubt: false,
        };
        p.attach(PLACE, at);
    });
    news.unwrap()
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

/// A world with a needs-system cue set of three members (`.cue` names no system in the tests'
/// systems) and a single nes file; their ids.
pub(crate) fn planted() -> (World, String, String) {
    planted_in(systems())
}

/// [`planted`] in a world with `systems`.
pub(crate) fn planted_in(systems: Systems) -> (World, String, String) {
    let mut w = World::with_systems(systems);
    let set = w.stage.entry(
        1,
        &[
            ("Disc.cue", b"cue"),
            ("Disc (Track 1).bin", b"one"),
            ("Disc (Track 2).bin", b"two"),
        ],
    );
    let one = w.stage.entry(0, &[("Game.nes", b"rom")]);
    let ids = ok(&w.run(&[set, one]).unwrap());
    (w, ids[0].clone(), ids[1].clone())
}

pub(crate) fn crashed(f: impl FnOnce()) {
    assert!(
        catch_unwind(AssertUnwindSafe(f)).is_err(),
        "the step did not die"
    );
}

/// The members of every entry of the index are in its folder and nothing else is below the
/// collection (no hidden folder, no folder the index does not name); the plan is empty. The
/// entries the index has, as (id, system).
pub(crate) fn agrees(w: &World) -> Vec<(String, String)> {
    let index = w.reread();
    let mut want: Vec<String> = Vec::new();
    for e in index.all() {
        let dir = layout::folder_of(&e.system);
        want.push(dir.to_owned());
        want.push(format!("{dir}/{}", e.id));
        for m in &e.members {
            want.push(format!("{dir}/{}/{}", e.id, m.name));
        }
    }
    let mut tree: Vec<String> = w.tree();
    // An empty system folder may stay (a folder of no entry, never a set).
    tree.retain(|p| p.contains('/') || want.contains(p));
    want.sort();
    want.dedup();
    tree.sort();
    assert_eq!(tree, want, "the collection is not what the index says");
    assert!(w.pending().is_empty(), "the plan was not ended");
    assert_eq!(
        w.collection.read().unwrap().index().unwrap(),
        &index,
        "memory and file differ"
    );
    index
        .all()
        .iter()
        .map(|e| (e.id.clone(), e.system.clone()))
        .collect()
}

/// Plant art for `ids` in the world's art folder (one file each, token "t1") and read it in.
pub(crate) fn with_art(w: &World, ids: &[&String]) {
    for id in ids {
        crate::art::tests::plant(w.art_dir.path(), &crate::art::tests::art(id, "t1"), 1);
    }
    w.art.load();
}

/// The names in the art folder, sorted.
pub(crate) fn art_files(w: &World) -> Vec<String> {
    let names = std::fs::read_dir(w.art_dir.path()).unwrap();
    let mut names: Vec<String> = names
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .collect();
    names.sort();
    names
}

pub(crate) fn art_of(w: &World, id: &str) -> String {
    w.art
        .tokens()
        .unwrap()
        .of(id, ruya_ids::ArtRole::Cover)
        .to_owned()
}
