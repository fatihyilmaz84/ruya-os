//! The job-table file of a service (ADR-026: each service owns its jobs, RUY-1330): what is
//! queued, running or paused and the last finished jobs, kept so a restarted service still knows
//! them. One home for the file's frame; what a job line holds is the service's ([`Line`]).
//!
//! **The file** is JSON Lines, UTF-8: a header `{"format":N,"counter":N}`, then one job per line,
//! at most [`MAX_TABLE_BYTES`]. `counter` is the highest job number handed out (`job-<n>`, names
//! are never reused); at load it is at least the highest number of a job read. A job named twice
//! keeps its first line.
//!
//! **Read as untrusted input, with one policy for damage:**
//! - A line that does not decode ([`Line::decode`] says no, or a job named twice) is dropped and
//!   counted; the other lines are kept and the file is not moved.
//! - A file that cannot be read or parsed as a whole (an I/O error other than not-found, a
//!   folder, a link or anything else that is not a regular file where the file belongs, more than
//!   [`MAX_TABLE_BYTES`], not UTF-8, a header that is not `{"format":N,"counter":N}` with both
//!   numbers, format 0, or a format older than the service's) is renamed to `<name>.corrupt`
//!   (whatever is at that name, a file or a folder, is removed first: one kept, the older one
//!   replaced), logged once, and the service starts with an empty table. It is never overwritten
//!   in place.
//! - **Memory-only:** when that rename fails, or the header's format is newer than the service's
//!   (a bootc rollback, RUY-900: the newer image still needs that file, so it is not moved), the
//!   service starts with an empty table in memory and [`TableFile::save`] and
//!   [`TableFile::remove`] do nothing until the next start (logged once).
//!
//! **Forward-compatible (RUY-900):** a header key this module does not know is ignored, so a
//! file written by a newer image of the same format still reads; a service's [`Line::decode`]
//! ignores unknown keys on a job line the same way. A change an older reader must not misread
//! raises `format`.
//!
//! **Writes** go through [`ruya_fs::write_atomic`]: a fixed temporary file `<name>.tmp`, mode
//! 0600, flushed, renamed over the file, the folder flushed. The temporary name is fixed, so the
//! caller serialises its writes to one table (one lock around the save, as every service has).

use std::collections::HashSet;
use std::ffi::OsString;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

/// Most bytes of a table file; a longer file is corrupt.
pub const MAX_TABLE_BYTES: u64 = 1024 * 1024;
/// What a corrupt file's name gets.
pub const CORRUPT_SUFFIX: &str = ".corrupt";
/// The deepest folder at `<name>.corrupt` that is removed before a corrupt file takes its place
/// (counted as in `ruya_fs::Dir::remove`); a deeper one refuses the rename (memory-only).
pub const MAX_CORRUPT_DEPTH: usize = 8;

/// One job line of a table: the service's own record.
pub trait Line: Sized {
    /// The job of one line (no line feed), or `None` when the line breaks a rule of the service
    /// (it is then dropped). Unknown keys must be ignored (RUY-900).
    fn decode(line: &str) -> Option<Self>;
    /// The line of this job, without a line feed; `None` leaves the job out of the file.
    fn encode(&self) -> Option<String>;
    /// The job's name, `job-<n>`.
    fn id(&self) -> &str;
}

/// The number in `job-12`; `None` for anything else (`job-`, `job-+1`, `job-1a`).
pub fn job_number(id: &str) -> Option<u64> {
    let digits = id.strip_prefix("job-")?;
    if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    digits.parse().ok()
}

/// What a load found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Loaded<T> {
    /// The highest job number handed out.
    pub counter: u64,
    /// The jobs, in the file's order.
    pub jobs: Vec<T>,
    /// Lines that did not decode or named a job twice.
    pub dropped: usize,
    /// The file was renamed to `<name>.corrupt`.
    pub quarantined: bool,
}

impl<T> Loaded<T> {
    fn empty() -> Loaded<T> {
        Loaded {
            counter: 0,
            jobs: Vec::new(),
            dropped: 0,
            quarantined: false,
        }
    }
}

/// Why a file is not a table this service reads.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Unreadable {
    /// Cannot be read or parsed as a whole (the reason, for the log).
    Corrupt(String),
    /// Written by a newer image: this format.
    Newer(u64),
}

/// The content of a table of `format`: the header, then one line per job.
pub fn encode<T: Line>(format: u64, counter: u64, jobs: &[T]) -> String {
    let mut text = format!("{{\"format\":{format},\"counter\":{counter}}}\n");
    for job in jobs {
        // A line feed inside a line would split it; the services' JSON escapes it anyway.
        if let Some(line) = job.encode().filter(|l| !l.contains(['\n', '\r'])) {
            text.push_str(&line);
            text.push('\n');
        }
    }
    text
}

/// The table in `bytes` for a service of `format` (no I/O; [`TableFile::load`] reads the file).
pub fn parse<T: Line>(bytes: &[u8], format: u64) -> Result<Loaded<T>, Unreadable> {
    let corrupt = |why: &str| Err(Unreadable::Corrupt(why.to_string()));
    if bytes.len() as u64 > MAX_TABLE_BYTES {
        return corrupt("it is larger than 1 MiB");
    }
    let Ok(text) = std::str::from_utf8(bytes) else {
        return corrupt("it is not UTF-8 text");
    };
    let mut lines = text.lines();
    let header = lines
        .next()
        .and_then(|l| serde_json::from_str::<serde_json::Value>(l).ok());
    let numbers = header.as_ref().and_then(|h| {
        let num = |key: &str| h.get(key).and_then(serde_json::Value::as_u64);
        Some((num("format")?, num("counter")?))
    });
    let Some((found, mut counter)) = numbers else {
        return corrupt("its first line is not a job-table header");
    };
    check_format(found, format)?;
    let mut jobs: Vec<T> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let mut dropped = 0;
    for line in lines {
        match T::decode(line) {
            Some(job) if seen.insert(job.id().to_string()) => {
                counter = counter.max(job_number(job.id()).unwrap_or(0));
                jobs.push(job);
            }
            _ => dropped += 1,
        }
    }
    Ok(Loaded {
        counter,
        jobs,
        dropped,
        quarantined: false,
    })
}

/// The format rule of the damage policy: a file of a newer format than the service's is
/// [`Unreadable::Newer`] (left alone), any other format but the service's (format 0, an older
/// one) is corrupt. Every [`StateFile`] parser checks its format with it.
pub fn check_format(found: u64, format: u64) -> Result<(), Unreadable> {
    if found > format {
        return Err(Unreadable::Newer(found));
    }
    if found != format {
        return Err(Unreadable::Corrupt(format!(
            "its format {found} is not {format}"
        )));
    }
    Ok(())
}

/// What [`StateFile::load`] found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StateRead<T> {
    /// No file: the caller starts from its defaults.
    Absent,
    /// The file, parsed.
    Parsed(T),
    /// The file was damaged and is moved aside to `<name>.corrupt`: start from the defaults.
    Quarantined,
    /// The file is left as it is (a newer format, or the move aside failed): start from the
    /// defaults, kept in memory only until the next start.
    LeftAlone,
}

/// The one holder of this module's damage policy for a small state file of rebuildable data
/// (`services/PATTERNS.md`, "A damaged state file"): a job table ([`TableFile`]) and ruya-gamedata's
/// manager settings. The caller parses (with [`check_format`] for its format); this decides what
/// a damaged file becomes, when the state is kept in memory only, and that `save` and `remove`
/// then do nothing.
#[derive(Debug)]
pub struct StateFile {
    path: PathBuf,
    cap: u64,
    /// What the file is, for the journal ("job table", "settings").
    what: &'static str,
    memory_only: bool,
}

impl StateFile {
    /// The file at `path` (its folder is the service's own, trusted), at most `cap` bytes.
    pub fn new(path: impl Into<PathBuf>, cap: u64, what: &'static str) -> StateFile {
        StateFile {
            path: path.into(),
            cap,
            what,
            memory_only: false,
        }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Whether this start keeps the state in memory only.
    pub fn memory_only(&self) -> bool {
        self.memory_only
    }

    /// Read the file once at start with `parse`. Never fails: what was found is the answer, a
    /// damaged file is moved aside (or left alone when that fails, memory-only), a newer format
    /// is left alone (memory-only), and what happened is logged once.
    pub fn load<T>(&mut self, parse: impl FnOnce(&[u8]) -> Result<T, Unreadable>) -> StateRead<T> {
        let bytes = match read_capped(&self.path, self.cap) {
            Ok(Some(bytes)) => bytes,
            Ok(None) => return StateRead::Absent,
            Err(e) => return self.quarantine(&format!("it cannot be read ({e})")),
        };
        match parse(&bytes) {
            Ok(parsed) => StateRead::Parsed(parsed),
            Err(Unreadable::Newer(found)) => {
                self.memory_only = true;
                eprintln!(
                    "{} {}: format {found} is newer than this service's (a newer image wrote it); \
                     left as it is, kept in memory only until the next start",
                    self.what,
                    self.path.display()
                );
                StateRead::LeftAlone
            }
            Err(Unreadable::Corrupt(why)) => self.quarantine(&why),
        }
    }

    /// Write `bytes` (atomically, 0600); nothing in memory-only mode. The caller serialises its
    /// calls (the temporary file's name is fixed).
    pub fn save(&self, bytes: &[u8]) -> io::Result<()> {
        if self.memory_only {
            return Ok(());
        }
        ruya_fs::write_atomic(&self.path, bytes)
    }

    /// Remove the file (no file is not an error); nothing in memory-only mode.
    pub fn remove(&self) -> io::Result<()> {
        if self.memory_only {
            return Ok(());
        }
        match std::fs::remove_file(&self.path) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
            r => r,
        }
    }

    /// Move the damaged file aside; memory-only when that fails.
    fn quarantine<T>(&mut self, why: &str) -> StateRead<T> {
        let aside = corrupt_path(&self.path);
        match move_aside(&self.path) {
            Ok(()) => {
                eprintln!(
                    "{} {} is damaged: {why}; moved to {}, starting from nothing",
                    self.what,
                    self.path.display(),
                    aside.display()
                );
                StateRead::Quarantined
            }
            Err(e) => {
                self.memory_only = true;
                eprintln!(
                    "{} {} is damaged: {why}; moving it to {} failed ({e}), kept in memory only \
                     until the next start",
                    self.what,
                    self.path.display(),
                    aside.display()
                );
                StateRead::LeftAlone
            }
        }
    }
}

/// A service's job-table file: the job table's format on a [`StateFile`].
#[derive(Debug)]
pub struct TableFile {
    file: StateFile,
    format: u64,
}

impl TableFile {
    /// The table at `path` (its folder is the service's own, trusted) of `format`, the format
    /// this service writes.
    pub fn new(path: impl Into<PathBuf>, format: u64) -> TableFile {
        TableFile {
            file: StateFile::new(path, MAX_TABLE_BYTES, "job table"),
            format,
        }
    }

    /// The file's path.
    pub fn path(&self) -> &Path {
        self.file.path()
    }

    /// Where a corrupt file goes: `<name>.corrupt`, next to it.
    pub fn corrupt_path(&self) -> PathBuf {
        corrupt_path(self.file.path())
    }

    /// Whether this start keeps the table in memory only (see the module).
    pub fn memory_only(&self) -> bool {
        self.file.memory_only()
    }

    /// Read the table once at start. Never fails: an absent file is an empty table, a damaged one
    /// is moved aside or left alone as the module says, and what happened is logged once.
    pub fn load<T: Line>(&mut self) -> Loaded<T> {
        let format = self.format;
        match self.file.load(|bytes| parse(bytes, format)) {
            StateRead::Parsed(loaded) => {
                if loaded.dropped > 0 {
                    eprintln!(
                        "job table {}: {} unreadable lines dropped",
                        self.path().display(),
                        loaded.dropped
                    );
                }
                loaded
            }
            StateRead::Quarantined => Loaded {
                quarantined: true,
                ..Loaded::empty()
            },
            StateRead::Absent | StateRead::LeftAlone => Loaded::empty(),
        }
    }

    /// Write the table (atomically, 0600); nothing in memory-only mode. The caller serialises
    /// its calls (the temporary file's name is fixed).
    pub fn save<T: Line>(&self, counter: u64, jobs: &[T]) -> io::Result<()> {
        self.file
            .save(encode(self.format, counter, jobs).as_bytes())
    }

    /// Remove the file (no file is not an error); nothing in memory-only mode.
    pub fn remove(&self) -> io::Result<()> {
        self.file.remove()
    }
}

/// The read of this module's damage policy ([`StateFile::load`]): the bytes of the file at
/// `path`, `None` when nothing is there. A link, a folder or a device is refused by
/// `ruya_fs::open_file` (an error, so damaged); one byte past `cap` is read so a longer file is
/// seen as such.
fn read_capped(path: &Path, cap: u64) -> io::Result<Option<Vec<u8>>> {
    let file = match ruya_fs::open_file(path) {
        Ok(f) => f,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e),
    };
    let mut bytes = Vec::new();
    file.take(cap.saturating_add(1)).read_to_end(&mut bytes)?;
    Ok(Some(bytes))
}

/// Where the damaged file at `path` goes: `<name>.corrupt`, next to it.
pub fn corrupt_path(path: &Path) -> PathBuf {
    let mut name: OsString = path.file_name().unwrap_or_default().to_os_string();
    name.push(CORRUPT_SUFFIX);
    path.with_file_name(name)
}

/// The quarantine of this module's damage policy: renames the file at `path` (its folder is the
/// service's own) to [`corrupt_path`], whatever is at that name, a file or a folder, removed first
/// (one kept, the older one replaced); only [`StateFile`] calls it. An error leaves the file where
/// it was: the state is then kept in memory only until the next start.
fn move_aside(path: &Path) -> io::Result<()> {
    let (Some(name), Some(folder)) = (path.file_name(), path.parent()) else {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "the path names no file in a folder",
        ));
    };
    let folder = if folder.as_os_str().is_empty() {
        Path::new(".")
    } else {
        folder
    };
    let dir = ruya_fs::Dir::open(folder)?;
    let corrupt = corrupt_path(path);
    let corrupt_name = Path::new(corrupt.file_name().unwrap_or_default());
    // A rename does not replace a folder: the older `.corrupt`, whatever it is, goes first.
    dir.remove(corrupt_name, MAX_CORRUPT_DEPTH)?;
    dir.rename(Path::new(name), &dir, corrupt_name)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A test line: `<id>` or `<id> <word>`; a line with `bad` in it breaks the rule.
    #[derive(Debug, Clone, PartialEq, Eq)]
    struct Job(String);

    impl Line for Job {
        fn decode(line: &str) -> Option<Job> {
            let id = line.split(' ').next()?;
            (job_number(id).is_some() && !line.contains("bad")).then(|| Job(line.to_string()))
        }
        fn encode(&self) -> Option<String> {
            Some(self.0.clone())
        }
        fn id(&self) -> &str {
            self.0.split(' ').next().unwrap_or("")
        }
    }

    fn job(s: &str) -> Job {
        Job(s.to_string())
    }

    const FORMAT: u64 = 2;

    fn table_in(dir: &tempfile::TempDir) -> TableFile {
        TableFile::new(dir.path().join("jobs"), FORMAT)
    }

    fn good_file() -> String {
        encode(FORMAT, 3, &[job("job-1"), job("job-3 x")])
    }

    #[test]
    fn a_table_round_trips_and_its_header_is_the_frame() {
        let dir = tempfile::tempdir().unwrap();
        let mut t = table_in(&dir);
        let jobs = vec![job("job-1"), job("job-3 x")];
        t.save(3, &jobs).unwrap();
        assert_eq!(
            std::fs::read_to_string(t.path()).unwrap(),
            "{\"format\":2,\"counter\":3}\njob-1\njob-3 x\n"
        );
        let loaded = t.load::<Job>();
        assert_eq!(
            loaded,
            Loaded {
                counter: 3,
                jobs,
                dropped: 0,
                quarantined: false
            }
        );
        assert!(!t.memory_only());
        assert!(!dir.path().join("jobs.tmp").exists());
    }

    #[test]
    fn no_file_is_an_empty_table_and_nothing_is_written() {
        let dir = tempfile::tempdir().unwrap();
        let mut t = table_in(&dir);
        assert_eq!(t.load::<Job>(), Loaded::empty());
        assert!(!t.path().exists());
        assert!(!t.corrupt_path().exists());
    }

    #[test]
    fn a_bad_line_among_good_ones_loses_only_that_line() {
        let dir = tempfile::tempdir().unwrap();
        let mut t = table_in(&dir);
        let text = "{\"format\":2,\"counter\":1,\"later\":true}\njob-1\nbad job-2\n\
                    job-1 again\n{not json\n\njob-5 x\n";
        std::fs::write(t.path(), text).unwrap();
        let loaded = t.load::<Job>();
        assert_eq!(loaded.jobs, vec![job("job-1"), job("job-5 x")]);
        // The counter is at least the highest job read; a job named twice keeps its first line.
        assert_eq!(loaded.counter, 5);
        assert_eq!(loaded.dropped, 4);
        assert!(!loaded.quarantined);
        assert!(!t.memory_only());
        assert_eq!(std::fs::read_to_string(t.path()).unwrap(), text);
        assert!(!t.corrupt_path().exists());
    }

    #[test]
    fn job_names_are_job_and_a_number() {
        assert_eq!(job_number("job-12"), Some(12));
        for bad in ["job-", "job-1a", "job--1", "12", "job-+1", "job- 1"] {
            assert_eq!(job_number(bad), None, "{bad}");
        }
    }

    /// What a corrupt case puts where the file belongs.
    enum Put {
        Bytes(Vec<u8>),
        Folder,
    }

    fn put(path: &Path, what: &Put) {
        match what {
            Put::Bytes(b) => std::fs::write(path, b).unwrap(),
            Put::Folder => {
                std::fs::create_dir(path).unwrap();
                std::fs::write(path.join("inside"), b"kept").unwrap();
            }
        }
    }

    fn assert_is(path: &Path, what: &Put, case: &str) {
        match what {
            Put::Bytes(b) => assert_eq!(&std::fs::read(path).unwrap(), b, "{case}"),
            Put::Folder => assert_eq!(std::fs::read(path.join("inside")).unwrap(), b"kept"),
        }
    }

    /// Each file that cannot be read or parsed as a whole is moved to `jobs.corrupt` unchanged,
    /// the table starts empty, and the next save writes a fresh file.
    #[test]
    fn a_corrupt_file_is_moved_aside_whole_and_the_table_starts_empty() {
        let mut big = good_file().into_bytes();
        big.resize(MAX_TABLE_BYTES as usize + 1, b'\n');
        let cases: Vec<(&str, Put)> = vec![
            (
                "header not JSON",
                Put::Bytes(b"{format:2\njob-1\n".to_vec()),
            ),
            (
                "a Store v1 header",
                Put::Bytes(b"ruya-store-jobs 1\n".to_vec()),
            ),
            (
                "header without a counter",
                Put::Bytes(b"{\"format\":2}\njob-1\n".to_vec()),
            ),
            (
                "format 0",
                Put::Bytes(b"{\"format\":0,\"counter\":1}\njob-1\n".to_vec()),
            ),
            (
                "an older format",
                Put::Bytes(b"{\"format\":1,\"counter\":1}\njob-1\n".to_vec()),
            ),
            (
                "not UTF-8",
                Put::Bytes(b"{\"format\":2,\"counter\":1}\njob-1 \xff\xfe\n".to_vec()),
            ),
            ("binary", Put::Bytes(vec![0, 159, 146, 150, 0, 1])),
            ("empty", Put::Bytes(Vec::new())),
            (
                "truncated header",
                Put::Bytes(b"{\"format\":2,\"cou".to_vec()),
            ),
            ("over 1 MiB", Put::Bytes(big)),
            ("a folder in place of the file", Put::Folder),
        ];
        for (case, what) in &cases {
            let dir = tempfile::tempdir().unwrap();
            let mut t = table_in(&dir);
            put(t.path(), what);
            let loaded = t.load::<Job>();
            assert_eq!(
                loaded,
                Loaded {
                    counter: 0,
                    jobs: vec![],
                    dropped: 0,
                    quarantined: true
                },
                "{case}"
            );
            assert!(!t.memory_only(), "{case}");
            assert_is(&t.corrupt_path(), what, case);
            assert!(
                !t.path().exists(),
                "{case}: the damaged file is not left in place"
            );
            t.save(1, &[job("job-1")]).unwrap();
            assert_eq!(
                std::fs::read_to_string(t.path()).unwrap(),
                "{\"format\":2,\"counter\":1}\njob-1\n",
                "{case}"
            );
        }
    }

    /// One `.corrupt` is kept: an older file or folder there is replaced by the newer damage.
    #[test]
    fn an_older_corrupt_file_or_folder_is_replaced() {
        for older in [Put::Bytes(b"older damage".to_vec()), Put::Folder] {
            let dir = tempfile::tempdir().unwrap();
            let mut t = table_in(&dir);
            put(&t.corrupt_path(), &older);
            std::fs::write(t.path(), b"not a table").unwrap();
            assert!(t.load::<Job>().quarantined);
            assert_eq!(std::fs::read(t.corrupt_path()).unwrap(), b"not a table");
            assert!(!t.memory_only());
        }
    }

    /// A rename that fails (here: a `.corrupt` folder too deep to remove) keeps the table in
    /// memory: the damaged file stays as it was and no save or remove touches it.
    #[test]
    fn a_refused_rename_keeps_the_table_in_memory_only() {
        let dir = tempfile::tempdir().unwrap();
        let mut t = table_in(&dir);
        let mut deep = t.corrupt_path();
        for _ in 0..=MAX_CORRUPT_DEPTH + 1 {
            deep.push("d");
        }
        std::fs::create_dir_all(&deep).unwrap();
        std::fs::write(t.path(), b"not a table").unwrap();
        let loaded = t.load::<Job>();
        assert_eq!(loaded.jobs, vec![]);
        assert!(!loaded.quarantined);
        assert!(t.memory_only());
        t.save(1, &[job("job-1")]).unwrap();
        t.remove().unwrap();
        assert_eq!(std::fs::read(t.path()).unwrap(), b"not a table");
        assert!(!dir.path().join("jobs.tmp").exists());
        assert!(deep.exists());
    }

    /// RUY-900: a table a newer image wrote is left for it; this start keeps its table in memory.
    #[test]
    fn a_newer_format_is_left_untouched_and_the_table_is_memory_only() {
        let dir = tempfile::tempdir().unwrap();
        let mut t = table_in(&dir);
        let newer = "{\"format\":3,\"counter\":9}\nwhatever 3 means\n";
        std::fs::write(t.path(), newer).unwrap();
        let loaded = t.load::<Job>();
        assert_eq!(loaded, Loaded::empty());
        assert!(t.memory_only());
        t.save(1, &[job("job-1")]).unwrap();
        t.remove().unwrap();
        assert_eq!(std::fs::read_to_string(t.path()).unwrap(), newer);
        assert!(!t.corrupt_path().exists());
        assert!(!dir.path().join("jobs.tmp").exists());
    }

    #[test]
    fn remove_deletes_the_file_and_no_file_is_fine() {
        let dir = tempfile::tempdir().unwrap();
        let t = table_in(&dir);
        t.save(0, &[job("job-1")]).unwrap();
        t.remove().unwrap();
        assert!(!t.path().exists());
        t.remove().unwrap();
    }

    #[test]
    fn a_line_with_a_line_feed_is_left_out_of_the_file() {
        let text = encode(FORMAT, 2, &[job("job-1\njob-9"), job("job-2")]);
        assert_eq!(text, "{\"format\":2,\"counter\":2}\njob-2\n");
    }

    /// The file is the service's alone (05 §7): mode 0600 whatever the umask.
    #[cfg(target_os = "linux")]
    #[test]
    fn the_file_is_mode_0600() {
        use std::os::unix::fs::PermissionsExt as _;
        let dir = tempfile::tempdir().unwrap();
        let t = table_in(&dir);
        t.save(0, &[job("job-1")]).unwrap();
        let mode = std::fs::metadata(t.path()).unwrap().permissions().mode();
        assert_eq!(mode & 0o777, 0o600);
    }

    /// The one format rule every StateFile parser shares: newer is left alone, any other is
    /// corrupt.
    #[test]
    fn check_format_tells_newer_from_corrupt() {
        assert_eq!(check_format(2, 2), Ok(()));
        assert_eq!(check_format(3, 2), Err(Unreadable::Newer(3)));
        assert!(matches!(check_format(1, 2), Err(Unreadable::Corrupt(_))));
        assert!(matches!(check_format(0, 2), Err(Unreadable::Corrupt(_))));
    }

    /// A StateFile with another parser (a settings file) gets the same outcomes: absent, parsed,
    /// quarantined (one `.corrupt` kept), and memory-only for a newer format, where save writes
    /// nothing.
    #[test]
    fn a_state_file_applies_the_policy_to_any_parser() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("s.json");
        let parse = |b: &[u8]| -> Result<u64, Unreadable> {
            let n: u64 = std::str::from_utf8(b)
                .ok()
                .and_then(|s| s.trim().parse().ok())
                .ok_or_else(|| Unreadable::Corrupt("not a number".into()))?;
            check_format(n, 1).map(|()| n)
        };
        let mut f = StateFile::new(&path, 16, "test");
        assert_eq!(f.load(parse), StateRead::Absent);
        std::fs::write(&path, "1").unwrap();
        assert_eq!(f.load(parse), StateRead::Parsed(1));
        std::fs::write(&path, "x").unwrap();
        assert_eq!(f.load(parse), StateRead::Quarantined);
        assert_eq!(std::fs::read_to_string(corrupt_path(&path)).unwrap(), "x");
        std::fs::write(&path, "2").unwrap();
        let mut f = StateFile::new(&path, 16, "test");
        assert_eq!(f.load(parse), StateRead::LeftAlone);
        assert!(f.memory_only());
        f.save(b"1").unwrap();
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "2");
    }
}
