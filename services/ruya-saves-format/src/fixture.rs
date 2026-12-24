//! A folder in memory for tests: files, folders, links and FIFOs, with the times and inodes a real
//! file system would give them. A clone is the same folder, so a test can change it while the code
//! under test reads it.

use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsString;
use std::io;
use std::sync::{Arc, Mutex, MutexGuard};

use ruya_fs::walk::{list_capped, Listing, Meta, ScanSource};
use ruya_fs::{Kind, NotFollowed};

use crate::files::Files;

/// One entry of the folder.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Node {
    Folder,
    File(FileNode),
    Link,
    Fifo,
}

/// A regular file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileNode {
    pub bytes: Vec<u8>,
    /// What it says its size is: `bytes`' own, but for a file that stands for a big one.
    pub size: u64,
    pub ino: u64,
    /// The moment of the last write.
    pub changed: i64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct Tree {
    nodes: BTreeMap<String, Node>,
    /// Counts up with every change: the clock and the inodes.
    tick: i64,
    /// The path that goes when the folder is listed the next time.
    going: Option<(String, String)>,
    /// Folders and files that nobody may open, as with the mode 000.
    closed: BTreeSet<String>,
    /// What the disk gives an error for, its name aside.
    broken: BTreeSet<String>,
    /// Folders whose listing ends in an error after so many names.
    cut_lists: BTreeMap<String, usize>,
    /// Folders with one more entry, whose name is no text.
    unnamed: BTreeSet<String>,
}

/// The folder. Its root is `""`; the folders above an entry are made with it.
#[derive(Debug, Clone, Default)]
pub struct FakeFiles {
    tree: Arc<Mutex<Tree>>,
}

impl FakeFiles {
    pub fn new() -> FakeFiles {
        FakeFiles::default()
    }

    fn tree(&self) -> MutexGuard<'_, Tree> {
        self.tree.lock().expect("no test panics with the lock")
    }

    /// Puts `node` at `path`, over what is there.
    pub fn put(&self, path: &str, node: Node) {
        let mut tree = self.tree();
        tree.tick += 1;
        for (at, _) in path.match_indices('/') {
            let above = path[..at].to_owned();
            tree.nodes.entry(above).or_insert(Node::Folder);
        }
        tree.nodes.insert(path.to_owned(), node);
    }

    /// A new file, with an inode of its own also when one was there.
    pub fn file(&self, path: &str, bytes: &[u8]) -> &FakeFiles {
        self.big_file(path, bytes, bytes.len() as u64)
    }

    /// A file that says it has `size` bytes.
    pub fn big_file(&self, path: &str, bytes: &[u8], size: u64) -> &FakeFiles {
        let tick = self.tree().tick + 1;
        self.put(
            path,
            Node::File(FileNode {
                bytes: bytes.to_vec(),
                size,
                ino: tick.unsigned_abs(),
                changed: tick,
            }),
        );
        self
    }

    pub fn folder(&self, path: &str) -> &FakeFiles {
        self.put(path, Node::Folder);
        self
    }

    pub fn link(&self, path: &str) -> &FakeFiles {
        self.put(path, Node::Link);
        self
    }

    /// Takes `path` and everything in it away.
    pub fn take_away(&self, path: &str) {
        let below = format!("{path}/");
        let mut tree = self.tree();
        tree.tick += 1;
        tree.nodes
            .retain(|p, _| p != path && !p.starts_with(&below));
    }

    /// Takes `path` away as soon as the names in `folder` were read, once.
    pub fn take_away_after_list(&self, folder: &str, path: &str) {
        self.tree().going = Some((folder.to_owned(), path.to_owned()));
    }

    /// Lets nobody into `path`, as with the mode 000: what it is and weighs is known, nothing in it is.
    pub fn close(&self, path: &str) {
        self.tree().closed.insert(path.to_owned());
    }

    /// Makes every look at `path` and below it an I/O error; the folder above still names it.
    pub fn break_at(&self, path: &str) {
        self.tree().broken.insert(path.to_owned());
    }

    /// Undoes [`FakeFiles::close`], [`FakeFiles::break_at`] and [`FakeFiles::cut_list`] of `path`.
    pub fn mend(&self, path: &str) {
        let mut tree = self.tree();
        tree.closed.remove(path);
        tree.broken.remove(path);
        tree.cut_lists.remove(path);
    }

    /// The disk gives an error in the place of the names in `folder` after the first `after`.
    pub fn cut_list(&self, folder: &str, after: usize) {
        self.tree().cut_lists.insert(folder.to_owned(), after);
    }

    /// Puts an entry into `folder` whose name is not UTF-8.
    pub fn unnamed_entry(&self, folder: &str) {
        self.tree().unnamed.insert(folder.to_owned());
    }

    /// Every entry, by path.
    pub fn nodes(&self) -> BTreeMap<String, Node> {
        self.tree().nodes.clone()
    }

    /// Another folder with the same entries: what this one holds now.
    pub fn snapshot(&self) -> FakeFiles {
        FakeFiles {
            tree: Arc::new(Mutex::new(self.tree().clone())),
        }
    }

    /// The entry at `path`. A link above it is refused, as `ruya_fs::Dir` does.
    pub fn node(&self, path: &str) -> io::Result<Option<Node>> {
        let tree = self.tree();
        if path.is_empty() {
            return Ok(Some(Node::Folder));
        }
        if tree.broken.contains(path) {
            return Err(io::Error::other(format!("{path}: an I/O error")));
        }
        for (at, _) in path.match_indices('/') {
            if tree.broken.contains(&path[..at]) {
                return Err(io::Error::other(format!("{path}: an I/O error")));
            }
            if tree.closed.contains(&path[..at]) {
                return Err(io::ErrorKind::PermissionDenied.into());
            }
            match tree.nodes.get(&path[..at]) {
                Some(Node::Folder) => {}
                Some(Node::Link) => return Err(NotFollowed::error(&path[..at])),
                Some(_) => return Err(ruya_fs::not_a_folder(&path[..at])),
                None => return Ok(None),
            }
        }
        Ok(tree.nodes.get(path).cloned())
    }

    /// The regular file at `path`, or why there is none.
    pub fn regular(&self, path: &str) -> io::Result<FileNode> {
        match self.node(path)? {
            Some(Node::File(_)) if self.tree().closed.contains(path) => {
                Err(io::ErrorKind::PermissionDenied.into())
            }
            Some(Node::File(file)) => Ok(file),
            Some(Node::Link) => Err(NotFollowed::error(path)),
            Some(_) => Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!("{path} is not a regular file"),
            )),
            None => Err(io::ErrorKind::NotFound.into()),
        }
    }
}

impl ScanSource for FakeFiles {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        match self.node(dir) {
            Ok(Some(Node::Folder)) => {}
            Ok(_) => return Err(format!("{dir} is not a folder")),
            Err(e) => return Err(e.to_string()),
        }
        if self.tree().closed.contains(dir) {
            return Err(format!("{dir} is closed"));
        }
        let below = if dir.is_empty() {
            String::new()
        } else {
            format!("{dir}/")
        };
        let nodes = self.nodes();
        let mut tree = self.tree();
        let going = tree.going.take_if(|(folder, _)| folder == dir);
        let cut = tree.cut_lists.get(dir).copied();
        let unnamed = usize::from(tree.unnamed.contains(dir));
        drop(tree);
        if let Some((_, path)) = going {
            self.take_away(&path);
        }
        let names = nodes
            .keys()
            .filter_map(|p| p.strip_prefix(&below))
            .filter(|name| !name.is_empty() && !name.contains('/'))
            .map(|name| Ok(OsString::from(name)))
            .take(cut.unwrap_or(usize::MAX))
            .chain(cut.map(|_| Err(io::Error::other("an I/O error"))));
        let mut listing = list_capped(names, max, stop);
        listing.skipped += unnamed;
        Ok(listing)
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        let node = self.node(path).map_err(|e| e.to_string())?;
        let (kind, size, ino, changed) = match node.ok_or("nothing is there")? {
            Node::Folder => (Kind::Dir, 0, 0, 0),
            Node::File(f) => (Kind::File, f.size, f.ino, f.changed),
            Node::Link => (Kind::Link, 0, 0, 0),
            Node::Fifo => (Kind::Other, 0, 0, 0),
        };
        Ok(Meta {
            kind,
            bytes: size,
            size,
            dev: 1,
            ino,
            links: 1,
            modified: changed,
            changed,
        })
    }
}

impl Files for FakeFiles {
    fn kind(&self, path: &str) -> io::Result<Option<Kind>> {
        Ok(self.node(path)?.map(|node| match node {
            Node::Folder => Kind::Dir,
            Node::File(_) => Kind::File,
            Node::Link => Kind::Link,
            Node::Fifo => Kind::Other,
        }))
    }

    fn read(&self, path: &str, limit: u64) -> io::Result<Vec<u8>> {
        let file = self.regular(path)?;
        if file.size > limit {
            return Err(io::ErrorKind::InvalidData.into());
        }
        Ok(file.bytes)
    }

    fn hash(&self, path: &str, limit: u64) -> io::Result<Option<(String, u64)>> {
        let file = self.regular(path)?;
        let sha256 = ruya_play_format::sha256_hex(&file.bytes);
        Ok((file.size <= limit).then_some((sha256, file.size)))
    }
}
