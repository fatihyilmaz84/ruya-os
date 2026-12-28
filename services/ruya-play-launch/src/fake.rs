//! An in-memory [`LaunchOs`] for tests and development: a tree of files, folders and links, the
//! modes the launcher set, and a record of the programs run. It keeps the real one's rules: a link
//! is never followed by a read, a list, a write, a copy or a move.

use crate::door::{status, DoorClient, DoorError, DoorEvent, HeldRom};
use crate::os::{join, too_deep, Command, Exit, Kind, LaunchOs, NotFollowed, MAX_COPY_DEPTH};
use crate::windows::Server;
use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::io::{self, Read};
use std::time::Duration;

/// One node of the tree.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Node {
    /// A regular file and its bytes.
    File(Vec<u8>),
    /// A folder.
    Dir,
    /// A link and its target as written.
    Link(String),
}

/// What is in a file a program made.
pub const MADE: &[u8] = b"made by the runner";

/// How a program run ends, for the runs whose argv contains `needle`.
#[derive(Debug, Clone)]
pub struct RunRule {
    /// Matched against the argv joined with spaces.
    pub needle: String,
    /// How it ends.
    pub exit: Exit,
    /// How long it takes.
    pub took: Duration,
}

/// The fake.
#[derive(Debug, Clone, Default)]
pub struct FakeOs {
    /// Absolute path to node; folders above a node are present too.
    pub nodes: BTreeMap<String, Node>,
    /// Every program run, in order.
    pub runs: Vec<Command>,
    /// How runs end (first match); unmatched runs exit 0 after one second.
    pub rules: Vec<RunRule>,
    /// What a run leaves on the disk, by a text of its argv ([`Self::on_run_make`]).
    pub made_by: BTreeMap<String, Vec<String>>,
    /// Every log line.
    pub lines: RefCell<Vec<String>>,
    /// Paths whose [`LaunchOs::kind`] fails with this error instead of answering (an `EACCES`).
    pub kind_errors: BTreeMap<String, io::ErrorKind>,
    /// Paths whose [`LaunchOs::open`] fails with this error (an `EACCES` on a file that is there).
    pub open_errors: BTreeMap<String, io::ErrorKind>,
    /// The permission bits set with [`LaunchOs::set_mode`] (or copied with a node), by path; a
    /// node without one has the mode it was made with, which the fake does not model.
    pub modes: BTreeMap<String, u32>,
    /// Paths whose [`LaunchOs::rename`] (as the source) fails with this error, to cut a rebuild
    /// short at a known step.
    pub rename_errors: BTreeMap<String, io::ErrorKind>,
    /// Paths that nothing can be written at or below: [`LaunchOs::write_atomic`],
    /// [`LaunchOs::make_dirs`] and [`LaunchOs::copy`] (as the destination) fail with this error (a
    /// full disk).
    pub write_errors: BTreeMap<String, io::ErrorKind>,
    /// The fds [`LaunchOs::inherit`] let pass, in order.
    pub inherited: Vec<i32>,
    /// How many changes are left before the launcher is killed ([`Self::cut_after`]).
    pub changes_left: Option<usize>,
    /// The files [`LaunchOs::copy`] and the programs made since the last flush: a power cut empties them.
    pub unflushed: BTreeSet<String>,
    /// The files Wine's server writes as it ends: only [`LaunchOs::run_to_server_end`] waits for
    /// them.
    pub server_files: Vec<String>,
    /// How long the server takes to end after the last program did.
    pub server_took: Duration,
    /// How many times [`LaunchOs::sync`] was called.
    pub syncs: usize,
    /// The calls of [`LaunchOs::sync`] that fail, counted from 1, and with what.
    pub sync_errors: BTreeMap<usize, io::ErrorKind>,
}

fn parent(path: &str) -> Option<&str> {
    path.rfind('/')
        .map(|i| &path[..i])
        .filter(|p| !p.is_empty())
}

impl FakeOs {
    /// An empty tree.
    pub fn new() -> Self {
        Self::default()
    }

    fn add_parents(&mut self, path: &str) {
        let mut p = parent(path);
        while let Some(d) = p {
            self.nodes.entry(d.to_string()).or_insert(Node::Dir);
            p = parent(d);
        }
    }

    /// Put a file at `path` (its folders too).
    pub fn file(&mut self, path: &str, bytes: impl Into<Vec<u8>>) -> &mut Self {
        self.add_parents(path);
        self.nodes
            .insert(path.to_string(), Node::File(bytes.into()));
        self
    }

    /// Put a folder at `path`.
    pub fn dir(&mut self, path: &str) -> &mut Self {
        self.add_parents(path);
        self.nodes.insert(path.to_string(), Node::Dir);
        self
    }

    /// Put a link to `target` at `path`.
    pub fn link(&mut self, path: &str, target: &str) -> &mut Self {
        self.add_parents(path);
        self.nodes
            .insert(path.to_string(), Node::Link(target.to_string()));
        self
    }

    /// Make [`LaunchOs::kind`] of `path` fail with `kind` instead of answering (an `EACCES`).
    pub fn fail_kind(&mut self, path: &str, kind: io::ErrorKind) -> &mut Self {
        self.kind_errors.insert(path.to_string(), kind);
        self
    }

    /// Make [`LaunchOs::open`] of `path` fail with `kind` (the file is there, `kind` still answers).
    pub fn fail_open(&mut self, path: &str, kind: io::ErrorKind) -> &mut Self {
        self.open_errors.insert(path.to_string(), kind);
        self
    }

    /// Runs whose argv contains `needle` end with `exit` after `took`.
    pub fn on_run(&mut self, needle: &str, exit: Exit, took: Duration) -> &mut Self {
        self.rules.insert(
            0,
            RunRule {
                needle: needle.to_string(),
                exit,
                took,
            },
        );
        self
    }

    /// A run whose argv contains `needle` makes those of `files` that are not there ([`MADE`])
    /// before it ends; one that does not end with 0 in time makes the first half of them.
    pub fn on_run_make(&mut self, needle: &str, files: &[String]) -> &mut Self {
        self.made_by.insert(needle.to_string(), files.to_vec());
        self
    }

    /// The bytes of the file at `path`.
    pub fn read(&self, path: &str) -> Option<&[u8]> {
        match self.nodes.get(path) {
            Some(Node::File(b)) => Some(b),
            _ => None,
        }
    }

    /// Every path at or below `path`.
    pub fn below(&self, path: &str) -> Vec<String> {
        let inner = format!("{path}/");
        self.nodes
            .keys()
            .filter(|k| *k == path || k.starts_with(&inner))
            .cloned()
            .collect()
    }

    /// The folders of `base/rel` below `base` (the last part too when `last`) are folders, not
    /// links or files.
    fn check(&self, base: &str, rel: &str, last: bool) -> io::Result<()> {
        let parts: Vec<&str> = rel.split('/').filter(|c| !c.is_empty()).collect();
        let n = if last {
            parts.len()
        } else {
            parts.len().saturating_sub(1)
        };
        let mut cur = base.trim_end_matches('/').to_string();
        for part in &parts[..n] {
            cur = join(&cur, part);
            match self.nodes.get(&cur) {
                None | Some(Node::Dir) => {}
                Some(Node::Link(_)) => return Err(NotFollowed::error(&cur)),
                Some(Node::File(_)) => return Err(crate::os::not_a_folder(&cur)),
            }
        }
        Ok(())
    }

    /// `path` as a read on the real system sees it: links among its folders followed (at most 8
    /// hops), the link at its end too when `last`. Writes never resolve: they refuse ([`Self::check`]).
    pub fn resolve(&self, path: &str, last: bool) -> String {
        let mut cur = String::new();
        let parts: Vec<&str> = path.split('/').filter(|c| !c.is_empty()).collect();
        let mut hops = 0;
        for (i, part) in parts.iter().enumerate() {
            cur = format!("{cur}/{part}");
            while let Some(Node::Link(to)) = self.nodes.get(&cur) {
                if (i + 1 == parts.len() && !last) || hops == 8 {
                    break;
                }
                hops += 1;
                cur = if to.starts_with('/') {
                    to.trim_end_matches('/').to_string()
                } else {
                    join(parent(&cur).unwrap_or(""), to)
                };
            }
        }
        if cur.is_empty() {
            "/".into()
        } else {
            cur
        }
    }

    fn remove_node(&mut self, path: &str) {
        self.nodes.remove(path);
        self.modes.remove(path);
        self.unflushed.remove(path);
    }

    fn remove_tree(&mut self, path: &str) {
        for k in self.below(path) {
            self.remove_node(&k);
        }
    }

    /// Kill the launcher after `n` more changes: a node made, half a file copied, a node removed, a
    /// move, a mode, a flush. Every change and every program start after them fails, until [`Self::restart`].
    pub fn cut_after(&mut self, n: usize) -> &mut Self {
        self.changes_left = Some(n);
        self
    }

    /// The launcher can run again after a [`Self::cut_after`]; the disk is as the kill left it.
    pub fn restart(&mut self) -> &mut Self {
        self.changes_left = None;
        self
    }

    /// The power went, and the console is on again ([`Self::restart`]): a file copied since the
    /// last flush is there without its bytes. What [`LaunchOs::write_atomic`] wrote is flushed by
    /// that call and stays.
    pub fn power_cut(&mut self) -> &mut Self {
        for path in std::mem::take(&mut self.unflushed) {
            self.nodes.insert(path, Node::File(Vec::new()));
        }
        self.restart()
    }

    /// Write a file as a copy does, in two changes: a cut between them leaves half its bytes.
    fn write_file(&mut self, path: &str, bytes: &[u8]) -> io::Result<()> {
        for part in [&bytes[..bytes.len() / 2], bytes] {
            self.change()?;
            self.remove_tree(path);
            self.file(path, part);
            self.unflushed.insert(path.to_string());
        }
        Ok(())
    }

    /// Make the `n`-th call of [`LaunchOs::sync`] from now (1 is the next) fail with `kind`.
    pub fn fail_sync(&mut self, n: usize, kind: io::ErrorKind) -> &mut Self {
        self.sync_errors.insert(self.syncs + n, kind);
        self
    }

    fn alive(&self) -> io::Result<()> {
        match self.changes_left {
            Some(0) => Err(io::Error::other("the launcher was killed")),
            _ => Ok(()),
        }
    }

    /// One change: an error once the launcher is killed ([`Self::cut_after`]).
    fn change(&mut self) -> io::Result<()> {
        self.alive()?;
        if let Some(n) = &mut self.changes_left {
            *n -= 1;
        }
        Ok(())
    }

    /// Every node at or below `src` with its mode, at the path it has below `dst` instead (what a
    /// copy or a move of `src` to `dst` makes).
    fn subtree(&self, src: &str, dst: &str) -> Vec<(String, Node, Option<u32>)> {
        self.below(src)
            .into_iter()
            .map(|k| {
                let to = format!("{dst}{}", &k[src.len()..]);
                (to, self.nodes[&k].clone(), self.modes.get(&k).copied())
            })
            .collect()
    }

    /// Put `node` at `path`, with `mode` when it has one.
    fn put(&mut self, path: String, node: Node, mode: Option<u32>) {
        if let Some(m) = mode {
            self.modes.insert(path.clone(), m);
        }
        self.nodes.insert(path, node);
    }

    /// The mode set on `path`, if one was.
    pub fn mode(&self, path: &str) -> Option<u32> {
        self.modes.get(path).copied()
    }

    /// Make [`LaunchOs::rename`] of `path` (the source) fail with `kind`.
    pub fn fail_rename(&mut self, path: &str, kind: io::ErrorKind) -> &mut Self {
        self.rename_errors.insert(path.to_string(), kind);
        self
    }

    /// Make every write at or below `path` fail with `kind` ([`Self::write_errors`]).
    pub fn fail_write(&mut self, path: &str, kind: io::ErrorKind) -> &mut Self {
        self.write_errors.insert(path.to_string(), kind);
        self
    }

    fn writable(&self, path: &str) -> io::Result<()> {
        let hit = |at: &str| path == at || path.starts_with(&format!("{at}/"));
        match self.write_errors.iter().find(|(at, _)| hit(at)) {
            Some((_, kind)) => Err(io::Error::new(*kind, path.to_string())),
            None => Ok(()),
        }
    }
}

impl LaunchOs for FakeOs {
    fn kind(&self, base: &str, rel: &str) -> io::Result<Option<Kind>> {
        let path = join(base, rel);
        if let Some(kind) = self.kind_errors.get(&path) {
            return Err(io::Error::new(*kind, path));
        }
        self.check(base, rel, false)?;
        Ok(self
            .nodes
            .get(&self.resolve(&path, false))
            .map(|n| match n {
                Node::File(_) => Kind::File,
                Node::Dir => Kind::Dir,
                Node::Link(_) => Kind::Link,
            }))
    }

    fn list(&self, base: &str, rel: &str) -> io::Result<Vec<(String, Kind)>> {
        self.check(base, rel, true)?;
        let path = self.resolve(&join(base, rel), true);
        if self.nodes.get(&path) != Some(&Node::Dir) {
            return Err(io::Error::new(io::ErrorKind::NotFound, path.to_string()));
        }
        let inner = format!("{path}/");
        Ok(self
            .nodes
            .keys()
            .filter_map(|k| k.strip_prefix(&inner))
            .filter(|rest| !rest.contains('/'))
            .filter_map(|name| {
                let full = format!("{inner}{name}");
                self.kind(&full, "")
                    .ok()
                    .flatten()
                    .map(|k| (name.to_string(), k))
            })
            .collect())
    }

    fn open(&self, base: &str, rel: &str) -> io::Result<Box<dyn Read + '_>> {
        self.check(base, rel, false)?;
        let path = join(base, rel);
        if let Some(kind) = self.open_errors.get(&path) {
            return Err(io::Error::new(*kind, path));
        }
        match self.nodes.get(&self.resolve(&path, false)) {
            Some(Node::File(b)) => Ok(Box::new(io::Cursor::new(b.as_slice()))),
            Some(_) => Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "not a regular file",
            )),
            None => Err(io::Error::new(io::ErrorKind::NotFound, path)),
        }
    }

    fn make_dirs(&mut self, base: &str, rel: &str) -> io::Result<()> {
        self.check(base, rel, true)?;
        self.writable(&join(base, rel))?;
        let mut cur = base.trim_end_matches('/').to_string();
        for part in rel.split('/').filter(|c| !c.is_empty()) {
            cur = join(&cur, part);
            if !self.nodes.contains_key(&cur) {
                self.change()?;
                self.nodes.insert(cur.clone(), Node::Dir);
            }
        }
        Ok(())
    }

    fn copy(
        &mut self,
        src_base: &str,
        src_rel: &str,
        dst_base: &str,
        dst_rel: &str,
    ) -> io::Result<bool> {
        self.check(src_base, src_rel, false)?;
        let src = join(src_base, src_rel);
        if !self.nodes.contains_key(&src) {
            return Ok(false);
        }
        if let Some(deep) = self
            .below(&src)
            .iter()
            .find(|k| k[src.len()..].matches('/').count() > MAX_COPY_DEPTH)
        {
            return Err(too_deep(deep));
        }
        self.writable(&join(dst_base, dst_rel))?;
        let dst = self.make_parent(dst_base, dst_rel)?;
        let copied = self.subtree(&src, &dst);
        let merge = matches!(
            (self.nodes.get(&dst), self.nodes.get(&src)),
            (Some(Node::Dir), Some(Node::Dir))
        );
        self.alive()?;
        if !merge {
            self.remove_tree(&dst);
        }
        for (k, n, mode) in copied {
            if matches!(self.nodes.get(&k), Some(Node::Dir)) && n == Node::Dir {
                continue;
            }
            if let Node::File(bytes) = &n {
                self.write_file(&k, bytes)?;
            } else {
                self.change()?;
                self.remove_tree(&k);
            }
            self.put(k, n, mode);
        }
        Ok(true)
    }

    fn rename(
        &mut self,
        src_base: &str,
        src_rel: &str,
        dst_base: &str,
        dst_rel: &str,
    ) -> io::Result<()> {
        self.check(src_base, src_rel, false)?;
        let src = join(src_base, src_rel);
        if let Some(kind) = self.rename_errors.get(&src) {
            return Err(io::Error::new(*kind, src));
        }
        let Some(node) = self.nodes.get(&src).cloned() else {
            return Err(io::Error::new(io::ErrorKind::NotFound, src));
        };
        let dst = self.make_parent(dst_base, dst_rel)?;
        if dst == src {
            return Ok(());
        }
        match (self.nodes.get(&dst), &node) {
            (Some(Node::Dir), Node::Dir) if self.below(&dst).len() > 1 => {
                return Err(io::Error::other(format!(
                    "{dst} is a folder that is not empty"
                )))
            }
            (Some(Node::Dir), Node::File(_) | Node::Link(_)) => {
                return Err(io::Error::other(format!("{dst} is a folder")))
            }
            (Some(Node::File(_) | Node::Link(_)), Node::Dir) => {
                return Err(io::Error::other(format!("{dst} is not a folder")))
            }
            _ => {}
        }
        self.change()?;
        let moved = self.subtree(&src, &dst);
        let unflushed: Vec<String> = self
            .below(&src)
            .into_iter()
            .filter(|k| self.unflushed.contains(k))
            .map(|k| format!("{dst}{}", &k[src.len()..]))
            .collect();
        self.remove_tree(&src);
        self.remove_tree(&dst);
        for (k, n, mode) in moved {
            self.put(k, n, mode);
        }
        self.unflushed.extend(unflushed);
        Ok(())
    }

    fn set_mode(&mut self, base: &str, rel: &str, mode: u32) -> io::Result<()> {
        self.check(base, rel, false)?;
        let path = join(base, rel);
        match self.nodes.get(&path) {
            None => Err(io::Error::new(io::ErrorKind::NotFound, path)),
            Some(Node::Link(_)) => Err(NotFollowed::error(&path)),
            Some(_) => {
                self.change()?;
                self.modes.insert(path, mode);
                Ok(())
            }
        }
    }

    fn read_link(&self, base: &str, rel: &str) -> io::Result<String> {
        self.check(base, rel, false)?;
        let path = join(base, rel);
        match self.nodes.get(&path) {
            Some(Node::Link(to)) => Ok(to.clone()),
            Some(_) => Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                format!("{path} is not a link"),
            )),
            None => Err(io::Error::new(io::ErrorKind::NotFound, path)),
        }
    }

    fn remove(&mut self, base: &str, rel: &str) -> io::Result<()> {
        self.check(base, rel, false)?;
        // What is in a folder goes before the folder, as on a disk.
        for k in self.below(&join(base, rel)).into_iter().rev() {
            self.change()?;
            self.remove_node(&k);
        }
        Ok(())
    }

    fn symlink(&mut self, target: &str, base: &str, rel: &str) -> io::Result<()> {
        self.check(base, rel, false)?;
        let path = join(base, rel);
        self.change()?;
        self.remove_tree(&path);
        self.nodes.insert(path, Node::Link(target.to_string()));
        Ok(())
    }

    fn write_atomic(&mut self, base: &str, rel: &str, bytes: &[u8]) -> io::Result<()> {
        self.writable(&join(base, rel))?;
        let path = self.make_parent(base, rel)?;
        self.change()?;
        self.remove_tree(&path);
        self.nodes.insert(path, Node::File(bytes.to_vec()));
        Ok(())
    }

    fn sync(&mut self, _base: &str) -> io::Result<()> {
        self.change()?;
        self.syncs += 1;
        if let Some(kind) = self.sync_errors.get(&self.syncs) {
            return Err(io::Error::from(*kind));
        }
        self.unflushed.clear();
        Ok(())
    }

    fn sync_files(&mut self, base: &str, rel: &str, names: &[&str]) -> io::Result<usize> {
        self.check(base, rel, true)?;
        let (mut flushed, mut failed) = (0, None);
        for name in names {
            let path = join(&join(base, rel), name);
            match self.nodes.get(&path) {
                None => {}
                Some(Node::File(_)) => {
                    self.change()?;
                    self.unflushed.remove(&path);
                    flushed += 1;
                }
                Some(_) => failed = failed.or(Some(NotFollowed::error(&path))),
            }
        }
        failed.map_or(Ok(flushed), Err)
    }

    fn run(&mut self, cmds: &[Command], timeout: Duration) -> io::Result<(Exit, Duration)> {
        self.alive()?;
        let (mut exit, mut total) = (Exit::Code(0), Duration::ZERO);
        for cmd in cmds {
            self.runs.push(cmd.clone());
            let line = cmd.argv.join(" ");
            let (e, took) = self
                .rules
                .iter()
                .find(|r| line.contains(&r.needle))
                .map_or((Exit::Code(0), Duration::from_secs(1)), |r| {
                    (r.exit, r.took)
                });
            total += took;
            let made = self.made_by.iter().find(|(n, _)| line.contains(*n));
            let mut made = made.map_or_else(Vec::new, |(_, files)| files.clone());
            // As Proton does: a file that is there already is left as it is.
            made.retain(|path| !self.nodes.contains_key(path));
            if total > timeout || e != Exit::Code(0) {
                made.truncate(made.len() / 2);
            }
            for path in made {
                self.write_file(&path, MADE)?;
            }
            if total > timeout {
                return Ok((Exit::TimedOut, timeout));
            }
            exit = e;
            if exit != Exit::Code(0) {
                break;
            }
        }
        Ok((exit, total))
    }

    fn run_to_server_end(
        &mut self,
        cmds: &[Command],
        _server: &Server,
        timeout: Duration,
    ) -> io::Result<(Exit, Duration)> {
        let (exit, mut took) = self.run(cmds, timeout)?;
        if exit != Exit::Code(0) {
            return Ok((exit, took));
        }
        took += self.server_took;
        if took > timeout {
            return Ok((Exit::TimedOut, timeout));
        }
        for path in self.server_files.clone() {
            self.change()?;
            self.file(&path, MADE);
            self.unflushed.insert(path);
        }
        Ok((exit, took))
    }

    fn inherit(&mut self, fds: &[i32]) -> io::Result<()> {
        self.inherited.extend_from_slice(fds);
        Ok(())
    }

    fn log(&self, line: &str) {
        self.lines.borrow_mut().push(line.to_string());
    }
}

/// A door call as [`FakeDoor`] saw it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DoorCall {
    /// [`DoorClient::open`]: connected and subscribed.
    Open,
    /// `ListRoms("held")`.
    ListHeld,
    /// `RequestRomAccess("hash", {system, sha1s})`.
    RequestHash {
        /// The system asked for.
        system: String,
        /// The SHA-1s asked for.
        sha1s: Vec<String>,
    },
    /// `CancelRomAccess(request)`.
    Cancel(String),
    /// A wait for the next signal.
    Wait,
    /// `OpenRom(id)`.
    OpenRom(String),
    /// [`DoorClient::close`].
    Close,
}

/// A door that answers from a script and records every call: for the tests and development. New,
/// it is a console without a door: [`DoorClient::open`] fails as an unreachable bus does.
#[derive(Debug)]
pub struct FakeDoor {
    /// Every call, in order.
    pub calls: Vec<DoorCall>,
    /// What [`DoorClient::open`] answers.
    pub open: Result<(), DoorError>,
    /// The answers of `ListRoms("held")` in turn; the last one repeats.
    pub held: VecDeque<Result<(String, Vec<HeldRom>), DoorError>>,
    /// The answer of `RequestRomAccess`.
    pub request: Result<(String, String), DoorError>,
    /// The signals in turn, or the error a wait ends with; when none is left, a wait runs out
    /// (`None`).
    pub events: VecDeque<Result<DoorEvent, DoorError>>,
    /// The answer of `OpenRom`.
    pub opened: Result<(String, Vec<(String, i32)>), DoorError>,
}

impl Default for FakeDoor {
    fn default() -> Self {
        let none = || DoorError::Bus("no door in this fake".into());
        FakeDoor {
            calls: Vec::new(),
            open: Err(none()),
            held: VecDeque::new(),
            request: Err(none()),
            events: VecDeque::new(),
            opened: Err(none()),
        }
    }
}

impl FakeDoor {
    /// A console without a door.
    pub fn new() -> Self {
        Self::default()
    }

    /// A door the instance reaches, holding `held` (`ListRoms("held")` answers `ok` and them),
    /// whose requests open as `request-1` and whose `OpenRom` gives `opened` (`ok`).
    pub fn reachable(held: Vec<HeldRom>, opened: Vec<(String, i32)>) -> Self {
        FakeDoor {
            open: Ok(()),
            held: VecDeque::from([Ok((status::OK.to_string(), held))]),
            request: Ok((status::OK.to_string(), "request-1".to_string())),
            opened: Ok((status::OK.to_string(), opened)),
            ..Self::default()
        }
    }

    /// How many connections were opened.
    pub fn opens(&self) -> usize {
        self.calls.iter().filter(|c| **c == DoorCall::Open).count()
    }
}

impl DoorClient for FakeDoor {
    fn open(&mut self) -> Result<(), DoorError> {
        self.calls.push(DoorCall::Open);
        self.open.clone()
    }

    fn list_held(&mut self) -> Result<(String, Vec<HeldRom>), DoorError> {
        self.calls.push(DoorCall::ListHeld);
        let answer = if self.held.len() > 1 {
            self.held.pop_front()
        } else {
            self.held.front().cloned()
        };
        answer.unwrap_or_else(|| Err(DoorError::Bus("no answer scripted".into())))
    }

    fn request_hash(
        &mut self,
        system: &str,
        sha1s: &[String],
    ) -> Result<(String, String), DoorError> {
        self.calls.push(DoorCall::RequestHash {
            system: system.to_string(),
            sha1s: sha1s.to_vec(),
        });
        self.request.clone()
    }

    fn cancel_request(&mut self, request: &str) -> Result<String, DoorError> {
        self.calls.push(DoorCall::Cancel(request.to_string()));
        Ok(status::OK.to_string())
    }

    fn next_event(&mut self, _within: Duration) -> Result<Option<DoorEvent>, DoorError> {
        self.calls.push(DoorCall::Wait);
        self.events.pop_front().transpose()
    }

    fn open_rom(&mut self, id: &str) -> Result<(String, Vec<(String, i32)>), DoorError> {
        self.calls.push(DoorCall::OpenRom(id.to_string()));
        self.opened.clone()
    }

    fn close(&mut self) {
        self.calls.push(DoorCall::Close);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_never_pass_a_link() {
        let mut os = FakeOs::new();
        os.dir("/d")
            .link("/d/prefix", "/etc")
            .file("/etc/passwd", "root");
        let e = os.make_dirs("/d", "prefix/drive_c").unwrap_err();
        assert!(NotFollowed::is(&e));
        let e = os.write_atomic("/d", "prefix/x", b"y").unwrap_err();
        assert!(NotFollowed::is(&e));
        assert_eq!(os.below("/etc"), vec!["/etc", "/etc/passwd"]);
    }

    #[test]
    fn copy_keeps_links_as_links() {
        let mut os = FakeOs::new();
        os.file("/a/t/f", "x").link("/a/t/l", "/etc");
        assert!(os.copy("/a", "t", "/d", "p").unwrap());
        assert_eq!(os.read("/d/p/f"), Some(&b"x"[..]));
        assert_eq!(os.nodes.get("/d/p/l"), Some(&Node::Link("/etc".into())));
        assert!(!os.copy("/a", "none", "/d", "q").unwrap());
    }

    #[test]
    fn a_cut_stops_every_change_after_it_and_a_removal_ends_with_the_folder() {
        let mut os = FakeOs::new();
        os.file("/d/p/a", "1").file("/d/p/b", "2");
        os.cut_after(2);
        os.remove("/d", "p").unwrap_err();
        assert_eq!(os.below("/d/p"), ["/d/p"]);
        os.write_atomic("/d", "x", b"y").unwrap_err();
        os.sync("/d").unwrap_err();
        os.run(&[], Duration::ZERO).unwrap_err();
        os.restart().write_atomic("/d", "x", b"y").unwrap();
    }

    #[test]
    fn a_power_cut_empties_what_was_copied_after_the_last_flush() {
        let mut os = FakeOs::new();
        os.file("/a/f", "x");
        os.copy("/a", "f", "/d", "flushed").unwrap();
        os.sync("/d").unwrap();
        os.copy("/a", "f", "/d", "copied").unwrap();
        os.copy("/a", "f", "/d", "old-name").unwrap();
        os.rename("/d", "old-name", "/d", "moved").unwrap();
        os.write_atomic("/d", "written", b"x").unwrap();
        os.power_cut();
        let left = |p: &str| os.read(p).map(<[u8]>::len);
        assert_eq!(left("/d/flushed"), Some(1));
        assert_eq!(left("/d/written"), Some(1));
        assert_eq!(left("/d/copied"), Some(0));
        assert_eq!((left("/d/moved"), left("/d/old-name")), (Some(0), None));
    }

    #[test]
    fn a_long_run_times_out() {
        let mut os = FakeOs::new();
        os.on_run("slow", Exit::Code(0), Duration::from_secs(700));
        let cmd = Command {
            argv: vec!["slow".into()],
            env: BTreeMap::new(),
            cwd: "/".into(),
        };
        let (exit, _) = os.run(&[cmd], Duration::from_secs(600)).unwrap();
        assert_eq!(exit, Exit::TimedOut);
    }
}
