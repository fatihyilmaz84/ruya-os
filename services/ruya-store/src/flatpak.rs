//! Flatpak as the store sees it: a trait the core is written against (tests use the fake), the
//! parsers for the listing commands' output, the cancel token of a transaction, and the mapping of
//! failures to the contract's job statuses. The real thing is Linux-only: the listings run the
//! `flatpak` command (`flatpak_cli.rs`), the transactions run through libflatpak
//! (`transaction.rs`, RUY-28: the command prints no bytes, and with `--noninteractive` no
//! progress at all).

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::io::{BufRead, Cursor};
use std::sync::{Arc, Condvar, Mutex};
use std::time::Duration;

use crate::app::JobStatus;
use crate::refused::RefusedFor;
use ruya_flatpak::reserved::{ref_id, Reserved, ReservedRefs, SHARED_POINT_REMOTE};
use serde::{Deserialize, Serialize};

/// An app a remote offers.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RemoteApp {
    pub id: String,
    pub branch: String,
    pub installed_size: u64,
    /// Bytes an install downloads; 0 when flatpak printed none.
    pub download_size: u64,
}

/// An app installed system-wide.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InstalledApp {
    pub id: String,
    pub branch: String,
    pub remote: String,
    pub installed_size: u64,
    /// flatpak's version column; "" when the app names none.
    pub version: String,
    /// The deployed commit (the `active` column, as flatpak prints it); "" unknown. An update or
    /// a rollback that went through changes it.
    pub commit: String,
}

/// A software source (`flatpak remotes`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemoteInfo {
    pub name: String,
    pub title: String,
    /// Its address: a name whose address is another one is another source.
    pub url: String,
    pub enabled: bool,
    /// Commits and metadata are verified with a GPG key.
    pub signed: bool,
}

/// The AppStream catalogue flatpak keeps for a remote.
pub struct Appstream {
    /// The document, read as it is parsed (Flathub's is 54 MB).
    pub xml: Box<dyn BufRead + Send>,
    /// The directory of the `<size>x<size>` icon folders.
    pub icon_base: String,
}

/// One transaction.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Operation {
    /// `branch`: the catalogue's (stable first); libflatpak takes a full ref.
    Install {
        id: String,
        remote: String,
        branch: String,
    },
    Uninstall {
        id: String,
        delete_data: bool,
    },
    Update {
        id: String,
    },
    Rollback {
        id: String,
        commit: String,
    },
}

impl Operation {
    pub fn app(&self) -> &str {
        match self {
            Operation::Install { id, .. }
            | Operation::Uninstall { id, .. }
            | Operation::Update { id }
            | Operation::Rollback { id, .. } => id,
        }
    }

    /// The phase a job of this kind reports before its output says otherwise.
    pub fn phase(&self) -> Phase {
        match self {
            Operation::Install { .. } => Phase::Install,
            Operation::Uninstall { .. } => Phase::Remove,
            Operation::Update { .. } | Operation::Rollback { .. } => Phase::Update,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Phase {
    Download,
    Install,
    Update,
    Remove,
}

impl Phase {
    pub const ALL: [Phase; 4] = [
        Phase::Download,
        Phase::Install,
        Phase::Update,
        Phase::Remove,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Phase::Download => "download",
            Phase::Install => "install",
            Phase::Update => "update",
            Phase::Remove => "remove",
        }
    }
}

/// What a running transaction reports, as often as it likes (the service samples it).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Progress {
    /// Completion of the whole transaction as the source counts it (`Tally`: weighted by the
    /// operations' download sizes; libflatpak counts objects this boot already has, so a resumed
    /// run starts above 0).
    pub percent: u32,
    pub phase: Phase,
    /// The bytes libflatpak reports this run transferred so far (a resumed run counts the
    /// objects it reuses from this boot's staging directory too).
    pub bytes: u64,
    /// The sum of the operations' download sizes; 0 = unknown.
    pub total: u64,
}

/// The numbers of one transaction as libflatpak's signals report them (`transaction.rs` feeds it
/// from its handlers; pure, so the host tests run it): the operations' download sizes, the bytes
/// of the finished operations and of the running one, and its progress.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Tally {
    /// The operations' download sizes added up (`ready`), 0 = unknown.
    total: u64,
    operations: u32,
    finished_operations: u32,
    /// The download sizes of the finished operations, added up.
    finished_size: u64,
    /// The bytes of the finished operations, and of the running one.
    done_bytes: u64,
    current_bytes: u64,
    current_size: u64,
    current_phase: Option<Phase>,
}

impl Tally {
    /// The transaction is resolved (`ready`): the download size of each of its operations.
    pub fn ready(&mut self, sizes: &[u64]) {
        self.operations = u32::try_from(sizes.len()).unwrap_or(u32::MAX);
        self.total = sizes.iter().sum();
    }

    /// The next operation starts (`new-operation`).
    pub fn start_operation(&mut self, download_size: u64, phase: Phase) {
        self.current_bytes = 0;
        self.current_size = download_size;
        self.current_phase = Some(phase);
    }

    /// The running operation's `bytes_transferred`.
    pub fn transferred(&mut self, bytes: u64) {
        self.current_bytes = bytes;
    }

    /// The running operation is done (`operation-done`).
    pub fn operation_done(&mut self) {
        self.done_bytes += std::mem::take(&mut self.current_bytes);
        self.finished_size += std::mem::take(&mut self.current_size);
        self.finished_operations += 1;
    }

    /// The report with the running operation at `op_percent` (libflatpak's 0-100 for it). The
    /// whole transaction's percent weights each operation by its download size, so a 300 MB
    /// runtime counts thirty times a 10 MB app; by the count of operations when no size is known.
    pub fn report(&self, op_percent: i32) -> Progress {
        let op_percent = u64::from(op_percent.clamp(0, 100).unsigned_abs());
        let percent = if self.total > 0 {
            let done = u128::from(self.finished_size) * 100
                + u128::from(self.current_size) * u128::from(op_percent);
            u32::try_from(done / u128::from(self.total)).unwrap_or(100)
        } else {
            let operations = u64::from(self.operations.max(1));
            let done = u64::from(self.finished_operations).min(operations) * 100 + op_percent;
            u32::try_from(done / operations).unwrap_or(100)
        };
        let phase = match self.current_phase {
            // An install fetches first; once its bytes are in (or it needs none), it deploys.
            Some(Phase::Download)
                if self.current_size == 0 || self.current_bytes >= self.current_size =>
            {
                Phase::Install
            }
            Some(phase) => phase,
            None => Phase::Download,
        };
        Progress {
            percent: percent.min(100),
            phase,
            bytes: self.done_bytes + self.current_bytes,
            total: self.total,
        }
    }
}

/// The cancel of one running transaction: PauseJob and CancelJob call `cancel` from another
/// thread; the transaction registers how to stop (libflatpak's `GCancellable`) or polls.
#[derive(Default)]
pub struct Cancel {
    inner: Mutex<CancelState>,
}

#[derive(Default)]
struct CancelState {
    requested: bool,
    hook: Option<Box<dyn FnOnce() + Send>>,
}

impl Cancel {
    pub fn new() -> Arc<Self> {
        Arc::new(Cancel::default())
    }

    fn state(&self) -> std::sync::MutexGuard<'_, CancelState> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Asks the transaction to stop; again is a no-op. The hook runs once, outside the lock
    /// (`g_cancellable_cancel` runs its handlers in this call).
    pub fn cancel(&self) {
        let hook = {
            let mut state = self.state();
            if state.requested {
                return;
            }
            state.requested = true;
            state.hook.take()
        };
        if let Some(hook) = hook {
            hook();
        }
    }

    pub fn is_cancelled(&self) -> bool {
        self.state().requested
    }

    /// What `cancel` runs, once; at once (outside the lock) when the cancel came first. A later
    /// hook replaces one that has not run.
    pub fn on_cancel(&self, hook: Box<dyn FnOnce() + Send>) {
        let now = {
            let mut state = self.state();
            if state.requested {
                Some(hook)
            } else {
                state.hook = Some(hook);
                None
            }
        };
        if let Some(hook) = now {
            hook();
        }
    }

    /// Forgets the hook that has not run (the transaction it would stop is over).
    pub fn clear(&self) {
        self.state().hook = None;
    }
}

/// Why a transaction failed, as far as the user can act on it. Every failure carries Flatpak's own
/// words (libflatpak's error message, the command's last line): the job's `detail` (RUY-1316, a
/// remove ended `failed` with nothing to say why).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FlatpakError {
    Network(String),
    Signature(String),
    MissingRuntime(String),
    DiskFull(String),
    /// Not Flatpak's: the ready hook refused what the app asks for.
    Refused(RefusedFor, String),
    /// Not Flatpak's either: the app asks for a high-risk permission no admin approved.
    Unapproved(String),
    /// The transaction stopped because `Cancel::cancel` was called (a pause or a cancel).
    Cancelled,
    Other(String),
}

impl FlatpakError {
    pub fn job_status(&self) -> JobStatus {
        match self {
            FlatpakError::Cancelled => JobStatus::Cancelled,
            FlatpakError::Network(_) => JobStatus::Network,
            FlatpakError::Signature(_) => JobStatus::Signature,
            FlatpakError::MissingRuntime(_) => JobStatus::MissingRuntime,
            FlatpakError::DiskFull(_) => JobStatus::DiskFull,
            FlatpakError::Refused(..) => JobStatus::Refused,
            FlatpakError::Unapproved(_) => JobStatus::Forbidden,
            FlatpakError::Other(_) => JobStatus::Failed,
        }
    }

    /// Whether a network or a helper that went away can be the cause, so a job that ends with it while the system goes
    /// down was cut off (`Store::run_next`). A missing runtime too: Flatpak skips a remote it cannot reach when it looks
    /// for the runtime, and then says that it was not found.
    pub fn may_be_cut_off(&self) -> bool {
        match self {
            FlatpakError::Network(_) | FlatpakError::Other(_) | FlatpakError::MissingRuntime(_) => {
                true
            }
            FlatpakError::DiskFull(_)
            | FlatpakError::Refused(..)
            | FlatpakError::Unapproved(_)
            | FlatpakError::Signature(_)
            | FlatpakError::Cancelled => false,
        }
    }

    /// What Flatpak said, never empty for a failure; "" for a cancel (no failure).
    pub fn detail(&self) -> &str {
        match self {
            FlatpakError::Cancelled => "",
            FlatpakError::Network(text)
            | FlatpakError::Signature(text)
            | FlatpakError::MissingRuntime(text)
            | FlatpakError::DiskFull(text)
            | FlatpakError::Refused(_, text)
            | FlatpakError::Unapproved(text)
            | FlatpakError::Other(text) => {
                if text.trim().is_empty() {
                    SILENT
                } else {
                    text
                }
            }
        }
    }
}

/// The detail of a failure Flatpak gave no words for.
const SILENT: &str = "flatpak failed without saying why";

/// AddRemote's refusal of a remote Flatpak accepted without a signing key.
pub const NO_KEY: &str = "the remote has no signing key";

/// An app's ref as libflatpak lists the installed ones (`list_installed_refs_by_kind`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InstalledRef {
    pub id: String,
    pub arch: String,
    pub branch: String,
}

/// The full ref ("app/<id>/<arch>/<branch>") an update, rollback or remove of `id` acts on: the one
/// installed app of that id, whatever its branch (a lookup by id alone means branch `master` in
/// libflatpak, so it missed every `stable` app: RUY-1316). The machine's `arch` is preferred; an
/// id installed on several branches is refused (Flatpak would have to ask which one), as is one
/// that is not installed, both in words that name the refs.
pub fn installed_ref_of(
    refs: &[InstalledRef],
    id: &str,
    arch: &str,
) -> Result<String, FlatpakError> {
    let of_id: Vec<&InstalledRef> = refs.iter().filter(|r| r.id == id).collect();
    let native: Vec<&InstalledRef> = of_id.iter().copied().filter(|r| r.arch == arch).collect();
    let candidates = if native.is_empty() { of_id } else { native };
    let full = |r: &InstalledRef| format!("app/{}/{}/{}", r.id, r.arch, r.branch);
    match candidates.as_slice() {
        [] => Err(FlatpakError::Other(format!("app {id} is not installed"))),
        [one] => Ok(full(one)),
        several => Err(FlatpakError::Other(format!(
            "app {id} is installed more than once: {}",
            several
                .iter()
                .map(|r| full(r))
                .collect::<Vec<_>>()
                .join(", ")
        ))),
    }
}

/// One operation of a resolved transaction as the ready hook sees it (libflatpak's `ready` signal,
/// before anything is downloaded or deployed; `transaction.rs` reads them, the fake makes them).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResolvedOp {
    /// The full ref (`app/<id>/<arch>/<branch>`, `runtime/...`).
    pub reference: String,
    /// The remote it comes from (an update's: the ref's origin); "" when libflatpak names none.
    pub remote: String,
    /// Anything but an uninstall: an install or an update (a rollback is an update to a given
    /// commit; an operation type libflatpak adds later counts as deploying too).
    pub deploys: bool,
    /// Flatpak skips it (already at that commit): nothing of it is deployed.
    pub skipped: bool,
    /// The metadata it is about to deploy, as keyfile text; `None` when libflatpak has none.
    pub metadata: Option<String>,
    /// The commit it is about to deploy, in full; "" when libflatpak names none.
    pub commit: String,
}

/// The version of the job's app a transaction is about to deploy ([`deploys_of`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Deploy {
    pub metadata: String,
    pub commit: String,
}

/// An installed app a remote has a newer commit for (`Flatpak::updates`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AvailableUpdate {
    pub id: String,
    /// The newer commit as `flatpak remote-ls` prints it: its first digits ("" when not printed).
    pub commit: String,
}

impl AvailableUpdate {
    /// Whether it is the commit `full`.
    pub fn is_commit(&self, full: &str) -> bool {
        !self.commit.is_empty() && full.starts_with(&self.commit)
    }
}

/// The first deploy of a resolved transaction that the image's reserved refs forbid (ADR-048 A15
/// amendment (l).6 and (m), RUY-1668), as the job's failure text naming the ref; the ready hook
/// asks this before anything else. Every operation that deploys counts, the requested app and the
/// runtimes and extensions the transaction adds for it alike (an extension reaches an image app by
/// its name, never by the app the store was asked for); a skipped one deploys nothing. `reserved`
/// is the parsed file, or why it could not be read: then every deploy is refused (fail closed), an
/// uninstall still runs.
pub fn reserved_refusal(
    reserved: Result<&ReservedRefs, &str>,
    ops: &[ResolvedOp],
) -> Result<(), String> {
    for op in ops.iter().filter(|o| o.deploys && !o.skipped) {
        let reserved = reserved.map_err(|why| {
            format!(
                "{} is not deployed: the image's reserved refs cannot be read ({why})",
                op.reference
            )
        })?;
        let Some(id) = ref_id(&op.reference) else {
            return Err(format!(
                "'{}' is not deployed: not a ref the reserved refs can be checked against",
                op.reference
            ));
        };
        match reserved.covers(id, &op.remote) {
            None => {}
            Some(Reserved::Image) => {
                return Err(format!(
                    "{} is reserved for the image's own installation: no remote may deploy it",
                    op.reference
                ))
            }
            Some(Reserved::SharedPoint) => {
                return Err(format!(
                    "{} from {}: this extension's refs come from {SHARED_POINT_REMOTE} only",
                    op.reference,
                    if op.remote.is_empty() {
                        "an unnamed remote"
                    } else {
                        &op.remote
                    }
                ))
            }
        }
    }
    Ok(())
}

/// What the sandbox floor of `app` is written from before a transaction for it deploys (ADR-048
/// A15 amendment (b)): the version of each app operation that deploys, its metadata read: the job's own app only.
/// A runtime, an extension and an uninstall deploy no app. A skipped operation deploys nothing and
/// is passed over. An app operation without metadata, or one for another app, is an error: the
/// transaction must not deploy an app whose floor nobody wrote.
pub fn deploys_of(app: &str, ops: &[ResolvedOp]) -> Result<Vec<Deploy>, String> {
    let mut out = Vec::new();
    for op in ops.iter().filter(|o| o.deploys) {
        let Some(id) = op
            .reference
            .strip_prefix("app/")
            .and_then(|r| r.split('/').next())
        else {
            continue;
        };
        if id != app {
            return Err(format!(
                "the transaction for {app} would also deploy {}",
                op.reference
            ));
        }
        if op.skipped {
            continue;
        }
        match &op.metadata {
            Some(metadata) => out.push(Deploy {
                metadata: metadata.clone(),
                commit: op.commit.clone(),
            }),
            None => {
                return Err(format!(
                    "the metadata of {} cannot be read before it is deployed",
                    op.reference
                ))
            }
        }
    }
    Ok(out)
}

/// What a transaction calls with each version of [`deploys_of`] before anything is deployed; an
/// error stops the transaction and is the job's failure (`ruya-store`: the app's override with its
/// sandbox floor, `Store::floor_before_deploy`).
pub type Ready<'a> = dyn FnMut(&Deploy) -> Result<(), FlatpakError> + 'a;

/// Everything the store does to Flatpak. Blocking; the caller keeps it off the async executor.
pub trait Flatpak: Send + Sync {
    /// The apps `remote` offers now, asked of the remote itself; an error when it cannot be read.
    /// Flatpak's own cached list is no substitute: every transaction empties that cache at its end
    /// (OSTree's prune drops it), so what the last good read said is kept by the service (`last_read.rs`).
    fn remote_apps(&self, remote: &str) -> Result<Vec<RemoteApp>, String>;
    fn installed(&self) -> Result<Vec<InstalledApp>, String>;
    /// The installed apps a newer commit exists for.
    fn updates(&self) -> Result<Vec<AvailableUpdate>, String>;
    fn remotes(&self) -> Result<Vec<RemoteInfo>, String>;
    /// The AppStream data flatpak has on the disk for `remote`.
    fn appstream(&self, remote: &str) -> Option<Appstream>;
    /// Names the version of that data; another name is other data. `None` without any.
    fn appstream_version(&self, remote: &str) -> Option<String>;
    /// The Flatpak `metadata` file of an app in a remote (its permissions), asked of the remote itself.
    /// `None` when it cannot be read; the installed version's is no substitute, an update may ask for
    /// more.
    fn metadata(&self, remote: &str, id: &str) -> Option<String>;
    /// The `metadata` file of the installed version of an app: the one Flatpak runs, read from the
    /// installation (no process).
    fn installed_metadata(&self, id: &str) -> Option<String>;
    /// Runs a transaction to its end, reporting its progress. `cancel` stops it early
    /// (`FlatpakError::Cancelled`); what was deployed by then stays deployed. Once the transaction
    /// is resolved and before it downloads or deploys anything, the resolved operations are held
    /// to the image's reserved refs ([`reserved_refusal`]), then `ready` is called on the caller's
    /// thread with each version of [`deploys_of`]; the first error ends the run. A refused ref is a
    /// `FlatpakError::Other`, the hook's own error comes back as it is.
    fn run(
        &self,
        op: &Operation,
        cancel: &Cancel,
        progress: &mut dyn FnMut(Progress),
        ready: &mut Ready<'_>,
    ) -> Result<(), FlatpakError>;
    /// Adds a system-wide remote. Never without signature verification.
    fn add_remote(&self, name: &str, url: &str) -> Result<(), FlatpakError>;
    /// Fetches the remote's AppStream data again (names, summaries, icons). A failure (no
    /// network) leaves the data flatpak already has.
    fn update_appstream(&self, remote: &str) -> Result<(), String>;
    /// What `flatpak --version` prints ("Flatpak 1.18.4"); `None` when it cannot be run.
    fn version(&self) -> Option<String>;
    /// The app's system-wide override as its file holds it (no process); "" without one.
    fn show_override(&self, id: &str) -> Result<String, String>;
    /// Every app's system-wide override keyfile by app id, read in one pass (the files of Flatpak's
    /// overrides directory, no process); an app without one is absent. What `show_override` reads
    /// for each of them. A file that cannot be read is left out and logged.
    fn overrides(&self) -> Result<BTreeMap<String, String>, String>;
    /// Adds `args` (`overrides::withdraw_args`) to the app's override.
    fn add_override(&self, id: &str, args: &[String]) -> Result<(), String>;
    /// Removes the app's override, whoever wrote it (`flatpak override --reset`).
    fn reset_override(&self, id: &str) -> Result<(), String>;
    /// Replaces the app's override with `keyfile` (`overrides::render`: the sandbox floor and the
    /// withdrawals), whole and at once; "" removes it. `flatpak override` cannot write a whole
    /// keyfile, so this writes Flatpak's file itself.
    fn write_override(&self, id: &str, keyfile: &str) -> Result<(), String>;
}

/// The longest a `flatpak` command may take, in seconds: a caller waits for its answer (`Install` reads the
/// app's metadata from the remote before it answers), and a remote can keep a connection open and say nothing.
/// The two that fetch whole lists get more.
fn limit_s(args: &[&str]) -> u32 {
    match args.first() {
        Some(&("remote-ls" | "update")) => 600,
        _ => 60,
    }
}

/// The command line of a `flatpak` command that ends within its limit, by coreutils' `timeout`: it stops the
/// command and what the command started.
pub fn limited(args: &[&str]) -> (&'static str, Vec<String>) {
    let limit = limit_s(args).to_string();
    let own = ["--kill-after=5", &limit, "flatpak"];
    let line = own.iter().chain(args).map(|&arg| arg.to_owned());
    ("timeout", line.collect())
}

/// What the end of a [`limited`] command says: stdout on success, the error text on a failure. At the limit
/// `timeout` exits with 124, or dies of the SIGKILL it sends (no code).
pub fn answer(args: &[&str], code: Option<i32>, out: &[u8], err: &[u8]) -> Result<String, String> {
    match code {
        Some(0) => Ok(String::from_utf8_lossy(out).into_owned()),
        Some(124) | None => {
            let (what, limit) = (args.first().unwrap_or(&""), limit_s(args));
            Err(format!("flatpak {what}: no answer within {limit} s"))
        }
        Some(_) => Err(String::from_utf8_lossy(err).trim().to_owned()),
    }
}

/// Maps the error text of `flatpak` to what the user can do about it. The first match wins, the
/// most specific causes first.
pub fn classify_error(stderr: &str) -> FlatpakError {
    let text = stderr.to_lowercase();
    let has = |needles: &[&str]| needles.iter().any(|n| text.contains(n));
    // The last line that says something (a terminal's output can end in blank lines); never an
    // empty detail, which the journal shows as `failed: ` (RUY-679: `Remote "x" not found`).
    let line = stderr
        .lines()
        .map(|l| l.trim_matches(|c: char| c.is_control() || c.is_whitespace()))
        .rev()
        .find(|l| !l.is_empty())
        .unwrap_or(SILENT)
        .to_owned();
    if has(&["no space left", "not enough disk space", "disk full"]) {
        FlatpakError::DiskFull(line)
    } else if has(&["gpg", "signature", "untrusted"]) {
        FlatpakError::Signature(line)
    } else if has(&[
        "unable to connect",
        "could not resolve",
        "couldn't resolve",
        "network is unreachable",
        "temporary failure in name resolution",
        "connection refused",
        "connection timed out",
        "server returned status",
        "unable to load summary",
        "failed to connect",
        // libcurl's own words (curl_easy_strerror) behind Flatpak's and OSTree's "While fetching <url>: [<code>] ". Not a
        // refused certificate (60) nor a failed write (23): those are no lost connection.
        "could not connect",
        "couldn't connect",
        "timeout was reached",
        "ssl connect error",
        "server returned nothing",
        "failed sending data to the peer",
        "failure when receiving data from the peer",
        "transferred a partial file",
        "framing layer",
    ]) {
        FlatpakError::Network(line)
    } else if (text.contains("runtime") || text.contains("sdk"))
        && has(&[
            "not found",
            "not installed",
            "nothing matches",
            "which was not found",
            "requires",
        ])
    {
        FlatpakError::MissingRuntime(line)
    } else {
        FlatpakError::Other(line)
    }
}

/// "12.3 MB", "512 bytes", "1.5 GB" (GLib's size format, a no-break space between number and
/// unit, powers of 1000) to bytes. Unreadable text is 0.
pub fn parse_size(text: &str) -> u64 {
    let mut parts = text.split_whitespace();
    let Some(number) = parts
        .next()
        .and_then(|n| n.replace(',', ".").parse::<f64>().ok())
    else {
        return 0;
    };
    let unit: u64 = match parts.next().unwrap_or("bytes") {
        "kB" | "KB" => 1_000,
        "MB" => 1_000_000,
        "GB" => 1_000_000_000,
        "TB" => 1_000_000_000_000,
        "KiB" => 1 << 10,
        "MiB" => 1 << 20,
        "GiB" => 1 << 30,
        _ => 1,
    };
    (number * unit as f64) as u64
}

/// Splits tab-separated rows, skipping blank lines.
fn rows(output: &str) -> impl Iterator<Item = Vec<&str>> {
    output
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| l.split('\t').map(str::trim).collect())
}

/// `flatpak remote-ls --app --columns=application,branch,installed-size,download-size <remote>`. An
/// app in several branches is listed once, `stable` first.
pub fn parse_remote_ls(output: &str) -> Vec<RemoteApp> {
    let mut apps: Vec<RemoteApp> = Vec::new();
    let mut places: HashMap<String, usize> = HashMap::new();
    for row in rows(output) {
        let [id, branch, size, ..] = row[..] else {
            continue;
        };
        let download = row.get(3).copied().unwrap_or("");
        let app = RemoteApp {
            id: id.to_owned(),
            branch: branch.to_owned(),
            installed_size: parse_size(size),
            download_size: parse_size(download),
        };
        match places.get(id) {
            Some(&at) => {
                if apps[at].branch != "stable" && app.branch == "stable" {
                    apps[at] = app;
                }
            }
            None => {
                places.insert(app.id.clone(), apps.len());
                apps.push(app);
            }
        }
    }
    apps
}

/// Takes back the error of `Flatpak::update_appstream` that says only that the remote has no AppStream
/// data (a `.play` remote has none). Flatpak says it of a remote it cannot reach too, so the caller
/// has read the remote first.
pub fn no_appstream_offered(err: String) -> Result<(), String> {
    if err.contains("No such ref 'appstream") {
        Ok(())
    } else {
        Err(err)
    }
}

/// `flatpak list --app --columns=application,branch,origin,size,version,active`.
pub fn parse_installed(output: &str) -> Vec<InstalledApp> {
    rows(output)
        .filter_map(|row| match row[..] {
            [id, branch, remote, size, ..] => Some(InstalledApp {
                id: id.to_owned(),
                branch: branch.to_owned(),
                remote: remote.to_owned(),
                installed_size: parse_size(size),
                version: row.get(4).copied().unwrap_or("").to_owned(),
                commit: row.get(5).copied().unwrap_or("").to_owned(),
            }),
            _ => None,
        })
        .collect()
}

/// `flatpak remote-ls --app --updates --columns=application,commit`.
pub fn parse_updates(output: &str) -> Vec<AvailableUpdate> {
    rows(output)
        .map(|row| AvailableUpdate {
            id: row[0].to_owned(),
            commit: row.get(1).copied().unwrap_or("").to_owned(),
        })
        .collect()
}

/// `flatpak remotes --columns=name,title,url,options`; `options` is a comma list ("system",
/// "disabled", "no-gpg-verify", ...).
pub fn parse_remotes(output: &str) -> Vec<RemoteInfo> {
    rows(output)
        .filter(|row| !row[0].is_empty())
        .map(|row| {
            let options = row.get(3).copied().unwrap_or("");
            let has = |o: &str| options.split(',').any(|x| x.trim() == o);
            RemoteInfo {
                name: row[0].to_owned(),
                title: row
                    .get(1)
                    .filter(|t| !t.is_empty())
                    .unwrap_or(&row[0])
                    .to_string(),
                url: row.get(2).copied().unwrap_or("").to_owned(),
                enabled: !has("disabled"),
                signed: !has("no-gpg-verify"),
            }
        })
        .collect()
}

/// Scripted Flatpak for tests and `--session`: remotes with apps, installed apps, pending
/// updates, and an error to fail the next transaction with.
pub struct FakeFlatpak {
    state: Mutex<FakeState>,
}

#[derive(Default)]
struct FakeState {
    remotes: Vec<RemoteInfo>,
    /// What each remote offers, by the remote's name.
    available: Vec<(String, RemoteApp)>,
    /// The remotes that cannot be reached.
    unreachable: BTreeSet<String>,
    /// How many times a remote was asked for its apps.
    remote_reads: usize,
    /// How many times a remote's AppStream data was opened.
    appstream_reads: usize,
    installed: Vec<InstalledApp>,
    /// The newer commit of each app that has an update, in full.
    updates: BTreeMap<String, String>,
    appstream: HashMap<String, String>,
    /// What `update_appstream` fetches, per remote.
    appstream_fresh: HashMap<String, String>,
    appstream_updates: Vec<String>,
    metadata: HashMap<String, String>,
    installed_metadata: HashMap<String, String>,
    fail_next: Option<FlatpakError>,
    installed_fails: bool,
    updates_fail: bool,
    after_refusal: Option<Box<dyn FnOnce() + Send>>,
    /// How many times `installed()` (`flatpak list`) was read.
    installed_reads: usize,
    /// Runs once, right after the next `installed()` read, with the state unlocked.
    after_installed: Option<Box<dyn FnOnce() + Send>>,
    /// Runs once, right after the next `updates()` read, with the state unlocked.
    after_updates: Option<Box<dyn FnOnce() + Send>>,
    /// What the next transactions report, step by step, and the download size they know.
    steps: Vec<Step>,
    total: u64,
    /// Each runs once, right after the step with its index was reported, with the state
    /// unlocked: lets a test pause or cancel the job, or sample it, while it runs.
    at_step: Vec<(usize, Box<dyn FnOnce() + Send>)>,
    /// A cancel that arrives after the last step finds the app deployed (the install phase).
    deploys_before_cancel: bool,
    /// What the next transaction registers as its cancel hook (libflatpak's `GCancellable`).
    cancel_hook: Option<Box<dyn FnOnce() + Send>>,
    ran: Vec<Operation>,
    added: Vec<(String, String)>,
    /// `flatpak --version`; `None`: the command cannot be run.
    version: Option<String>,
    /// Override keyfiles by app id, as `flatpak override` writes them.
    overrides: HashMap<String, String>,
    /// Every `flatpak override` command line, in order (`ruya_flatpak::override_command`, ...).
    override_runs: Vec<Vec<String>>,
    /// The apps `show_override` was asked for, in order.
    override_reads: Vec<String>,
    override_fails: bool,
    /// The next `write_override` fails (once), the reads before it work.
    write_override_fails_once: bool,
    /// Runs once, right after the next `show_override` read, with the state unlocked.
    after_show_override: Option<Box<dyn FnOnce() + Send>>,
    at_reset_override: Option<Box<dyn FnOnce() + Send>>,
    /// Every `show_override` waits here for the other readers.
    show_meeting: Option<Arc<Meeting>>,
    /// The apps `installed_metadata` was asked for, in order.
    installed_metadata_reads: Vec<String>,
    /// Every `write_override`, in order: the app and the keyfile.
    override_writes: Vec<(String, String)>,
    /// Apps whose resolved operation has no metadata (`ResolvedOp::metadata` `None`).
    resolved_without_metadata: Vec<String>,
    /// Apps whose resolved operation Flatpak skips (already at that commit).
    resolved_skipped: Vec<String>,
    /// What each transaction of an app resolves besides the app itself, as libflatpak adds them
    /// (its runtime, a related extension): the app's id, the ref and its remote.
    related: Vec<(String, String, String)>,
    /// The image's reserved refs as the transactions read them: nothing by default (`--session`
    /// and the tests that do not ask), `Err` for a file that cannot be read.
    reserved: Option<Result<ReservedRefs, String>>,
}

/// A rendezvous for reads that must be inside the fake at the same time: `arrive` returns once
/// `readers` calls are in it (or `patience` ran out, which `met` then says). A reader that waits
/// for another one under a lock never meets it.
pub struct Meeting {
    readers: usize,
    patience: Duration,
    arrived: Mutex<usize>,
    all: Condvar,
    timed_out: Mutex<bool>,
}

impl Meeting {
    fn arrive(&self) {
        let mut arrived = self.arrived.lock().unwrap_or_else(|e| e.into_inner());
        *arrived += 1;
        self.all.notify_all();
        let (arrived, wait) = self
            .all
            .wait_timeout_while(arrived, self.patience, |n| *n < self.readers)
            .unwrap_or_else(|e| e.into_inner());
        drop(arrived);
        if wait.timed_out() {
            *self.timed_out.lock().unwrap_or_else(|e| e.into_inner()) = true;
        }
    }

    /// Whether every reader was inside at once (nobody waited in vain).
    pub fn met(&self) -> bool {
        !*self.timed_out.lock().unwrap_or_else(|e| e.into_inner())
    }
}

/// One progress report of the fake's transactions.
#[derive(Debug, Clone, Copy)]
struct Step {
    percent: u32,
    bytes: u64,
}

impl Default for FakeFlatpak {
    fn default() -> Self {
        FakeFlatpak {
            state: Mutex::new(FakeState {
                version: Some("Flatpak 1.18.4".to_owned()),
                ..FakeState::default()
            }),
        }
    }
}

impl FakeFlatpak {
    fn state(&self) -> std::sync::MutexGuard<'_, FakeState> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn with_remote(self, name: &str, title: &str, signed: bool) -> Self {
        let mut state = self.state();
        state.remotes.retain(|r| r.name != name);
        state.remotes.push(RemoteInfo {
            name: name.to_owned(),
            title: title.to_owned(),
            url: format!("https://example.org/{name}"),
            enabled: true,
            signed,
        });
        drop(state);
        self
    }

    pub fn with_app(self, remote: &str, id: &str, size: u64) -> Self {
        self.offer(remote, id, size);
        self
    }

    pub fn with_installed(self, remote: &str, id: &str, size: u64) -> Self {
        self.state()
            .installed
            .push(fake_installed(remote, id, size));
        self
    }

    /// An app installed on `branch` (the fake installs `stable`); again for a second branch of it.
    pub fn with_installed_branch(self, remote: &str, id: &str, branch: &str) -> Self {
        let mut app = fake_installed(remote, id, 0);
        app.branch = branch.to_owned();
        self.state().installed.push(app);
        self
    }

    pub fn with_download_size(self, id: &str, bytes: u64) -> Self {
        let mut state = self.state();
        for (_, a) in state.available.iter_mut().filter(|(_, a)| a.id == id) {
            a.download_size = bytes;
        }
        drop(state);
        self
    }

    pub fn with_installed_version(self, id: &str, version: &str) -> Self {
        for a in self.state().installed.iter_mut().filter(|a| a.id == id) {
            a.version = version.to_owned();
        }
        self
    }

    pub fn with_update(self, id: &str) -> Self {
        self.publish_update(id, FAKE_UPDATE);
        self
    }

    /// The remote's newest commit of an installed app is `commit` now.
    pub fn publish_update(&self, id: &str, commit: &str) {
        self.state()
            .updates
            .insert(id.to_owned(), commit.to_owned());
    }

    pub fn with_appstream(self, remote: &str, xml: &str) -> Self {
        self.state()
            .appstream
            .insert(remote.to_owned(), xml.to_owned());
        self
    }

    /// The AppStream data a successful `update_appstream` of `remote` fetches.
    pub fn with_fresh_appstream(self, remote: &str, xml: &str) -> Self {
        self.state()
            .appstream_fresh
            .insert(remote.to_owned(), xml.to_owned());
        self
    }

    /// No remote can be reached, as without a network.
    pub fn offline(self) -> Self {
        self.set_online(false);
        self
    }

    /// The network of every remote there is now.
    pub fn set_online(&self, online: bool) {
        let mut state = self.state();
        state.updates_fail = !online;
        state.unreachable = if online {
            BTreeSet::new()
        } else {
            state.remotes.iter().map(|r| r.name.clone()).collect()
        };
    }

    /// `remote` alone cannot be reached.
    pub fn lose_remote(&self, remote: &str) {
        self.state().unreachable.insert(remote.to_owned());
    }

    /// Another source has the name `remote` from now on (removed and added again outside the Store).
    /// The AppStream data on the disk stays, as Flatpak leaves it.
    pub fn replace_remote(&self, remote: &str, url: &str) {
        let mut state = self.state();
        state.available.retain(|(name, _)| name != remote);
        for r in state.remotes.iter_mut().filter(|r| r.name == remote) {
            url.clone_into(&mut r.url);
        }
    }

    /// `flatpak remote-modify --disable` or `--enable`.
    pub fn enable_remote(&self, remote: &str, enabled: bool) {
        let mut state = self.state();
        for r in state.remotes.iter_mut().filter(|r| r.name == remote) {
            r.enabled = enabled;
        }
    }

    /// `flatpak remote-delete`: its AppStream data goes with it.
    pub fn delete_remote(&self, remote: &str) {
        let mut state = self.state();
        state.remotes.retain(|r| r.name != remote);
        state.available.retain(|(name, _)| name != remote);
        state.appstream.remove(remote);
    }

    /// Runs `hook` once, right after the next `updates()` answered (the end of a read of the remotes),
    /// with the state unlocked.
    pub fn after_next_updates(&self, hook: impl FnOnce() + Send + 'static) {
        self.state().after_updates = Some(Box::new(hook));
    }

    /// `remote` offers `id` from now on.
    pub fn offer(&self, remote: &str, id: &str, size: u64) {
        let app = RemoteApp {
            id: id.to_owned(),
            branch: "stable".to_owned(),
            installed_size: size,
            download_size: 0,
        };
        self.state().available.push((remote.to_owned(), app));
    }

    /// (how often a remote was asked for its apps, how often AppStream data was opened).
    pub fn catalogue_reads(&self) -> (usize, usize) {
        let state = self.state();
        (state.remote_reads, state.appstream_reads)
    }

    pub fn appstream_updates(&self) -> Vec<String> {
        self.state().appstream_updates.clone()
    }

    pub fn with_metadata(self, id: &str, metadata: &str) -> Self {
        self.state()
            .metadata
            .insert(id.to_owned(), metadata.to_owned());
        self
    }

    /// Replaces the remote's metadata of an app (a new version was published).
    pub fn set_metadata(&self, id: &str, metadata: &str) {
        self.state()
            .metadata
            .insert(id.to_owned(), metadata.to_owned());
    }

    /// The metadata of the installed version, when it differs from the remote's.
    pub fn with_installed_metadata(self, id: &str, metadata: &str) -> Self {
        self.state()
            .installed_metadata
            .insert(id.to_owned(), metadata.to_owned());
        self
    }

    /// The installed version's metadata written again (an app committed anew over the same
    /// deployment, as `ruya-play` does for a newer metadata generation).
    pub fn set_installed_metadata(&self, id: &str, metadata: &str) {
        self.state()
            .installed_metadata
            .insert(id.to_owned(), metadata.to_owned());
    }

    /// The percentages the next transactions report (a download that goes 10, 60, 100), with no
    /// byte counts.
    pub fn with_progress(self, steps: &[u32]) -> Self {
        self.state().steps = steps
            .iter()
            .map(|&percent| Step { percent, bytes: 0 })
            .collect();
        self
    }

    /// The next transactions download `total` bytes in these steps of (percent, bytes so far).
    pub fn with_transfer(self, total: u64, steps: &[(u32, u64)]) -> Self {
        {
            let mut state = self.state();
            state.total = total;
            state.steps = steps
                .iter()
                .map(|&(percent, bytes)| Step { percent, bytes })
                .collect();
        }
        self
    }

    /// Runs `hook` once, right after the next transaction reported step `index` (0-based); hooks
    /// of the same step run in the order they were given. The transaction then stops if it was
    /// cancelled meanwhile.
    pub fn at_step(&self, index: usize, hook: impl FnOnce() + Send + 'static) {
        self.state().at_step.push((index, Box::new(hook)));
    }

    /// A cancel that comes after the last step reported finds the transaction deployed already
    /// (Flatpak was past the download): the app is installed and the run still ends cancelled.
    pub fn deploys_before_cancel(&self) {
        self.state().deploys_before_cancel = true;
    }

    /// The next transaction registers `hook` with its cancel token, as `transaction.rs` registers
    /// the cancel of libflatpak's `GCancellable`: it runs when the job is paused or cancelled.
    pub fn on_cancel(&self, hook: impl FnOnce() + Send + 'static) {
        self.state().cancel_hook = Some(Box::new(hook));
    }

    /// The remote no longer offers the app (it was removed from the source).
    pub fn remove_available(&self, id: &str) {
        self.state().available.retain(|(_, a)| a.id != id);
    }

    /// The next transaction fails with this error (once).
    pub fn fail_next(&self, error: FlatpakError) {
        self.state().fail_next = Some(error);
    }

    /// Whether `installed()` (`flatpak list`) fails from now on.
    pub fn set_installed_fails(&self, fails: bool) {
        self.state().installed_fails = fails;
    }

    /// Runs `hook` once when the ready hook has refused a version, before the transaction ends.
    pub fn after_refusal(&self, hook: impl FnOnce() + Send + 'static) {
        self.state().after_refusal = Some(Box::new(hook));
    }

    /// Whether `updates()` (`flatpak remote-ls --updates`) fails from now on, as without a network.
    pub fn set_updates_fail(&self, fails: bool) {
        self.state().updates_fail = fails;
    }

    /// Runs `hook` once after the next `installed()` returned its list: lets a test play out
    /// what else happens while `flatpak list` runs.
    pub fn after_next_installed(&self, hook: impl FnOnce() + Send + 'static) {
        self.state().after_installed = Some(Box::new(hook));
    }

    /// An app installed behind the Store's back (`flatpak install` by hand).
    pub fn add_installed(&self, remote: &str, id: &str, size: u64) {
        self.state()
            .installed
            .push(fake_installed(remote, id, size));
    }

    /// The deployed commit of an installed app ("" when it is not installed).
    pub fn commit_of(&self, id: &str) -> String {
        self.state()
            .installed
            .iter()
            .find(|a| a.id == id)
            .map(|a| a.commit.clone())
            .unwrap_or_default()
    }

    /// An app removed behind the Store's back (`flatpak uninstall` by hand).
    pub fn remove_installed(&self, id: &str) {
        let mut state = self.state();
        state.installed.retain(|a| a.id != id);
        state.updates.remove(id);
    }

    pub fn ran(&self) -> Vec<Operation> {
        self.state().ran.clone()
    }

    pub fn added(&self) -> Vec<(String, String)> {
        self.state().added.clone()
    }

    /// What `flatpak --version` prints (`None`: it cannot be run).
    pub fn with_version(self, version: Option<&str>) -> Self {
        self.state().version = version.map(str::to_owned);
        self
    }

    /// An override that is there already (written by hand, or by an earlier run).
    pub fn with_override(self, id: &str, keyfile: &str) -> Self {
        self.state()
            .overrides
            .insert(id.to_owned(), keyfile.to_owned());
        self
    }

    /// The app's override as `flatpak override --show` prints it.
    pub fn override_of(&self, id: &str) -> String {
        self.state().overrides.get(id).cloned().unwrap_or_default()
    }

    /// The `flatpak override` command lines run so far.
    pub fn override_runs(&self) -> Vec<Vec<String>> {
        self.state().override_runs.clone()
    }

    /// The apps `show_override` was asked for, in order (one file read each).
    pub fn override_reads(&self) -> Vec<String> {
        self.state().override_reads.clone()
    }

    /// Whether `flatpak override` fails from now on.
    pub fn set_override_fails(&self, fails: bool) {
        self.state().override_fails = fails;
    }

    /// The next `write_override` fails, once (a restore or a reset that read the override and
    /// cannot write it).
    pub fn fail_next_write_override(&self) {
        self.state().write_override_fails_once = true;
    }

    /// Runs `hook` once after the next `show_override` returned: lets a test play out a call that
    /// comes in between a change's read of the override and its write.
    pub fn after_next_show_override(&self, hook: impl FnOnce() + Send + 'static) {
        self.state().after_show_override = Some(Box::new(hook));
    }

    /// Runs `hook` once when the next `reset_override` begins.
    pub fn at_next_reset_override(&self, hook: impl FnOnce() + Send + 'static) {
        self.state().at_reset_override = Some(Box::new(hook));
    }

    /// What a transaction that went through leaves in the installation.
    fn apply(&self, op: &Operation) {
        let mut state = self.state();
        match op {
            Operation::Install { id, remote, .. } => {
                let size = state
                    .available
                    .iter()
                    .find(|(_, a)| a.id == *id)
                    .map_or(0, |(_, a)| a.installed_size);
                if !state.installed.iter().any(|a| a.id == *id) {
                    state.installed.push(fake_installed(remote, id, size));
                }
            }
            Operation::Uninstall { id, .. } => {
                state.installed.retain(|a| a.id != *id);
                state.updates.remove(id);
            }
            Operation::Update { id } => {
                state.updates.remove(id);
                for app in state.installed.iter_mut().filter(|a| a.id == *id) {
                    app.commit = format!("{}u", app.commit);
                }
            }
            Operation::Rollback { id, commit } => {
                state.updates.remove(id);
                for app in state.installed.iter_mut().filter(|a| a.id == *id) {
                    app.commit.clone_from(commit);
                }
            }
        }
    }

    /// Makes every `show_override` wait until `readers` of them are inside, for up to `patience`.
    /// The returned meeting says whether they all were (a read that queues behind another never
    /// meets it).
    pub fn readers_meet(&self, readers: usize, patience: Duration) -> Arc<Meeting> {
        let meeting = Arc::new(Meeting {
            readers,
            patience,
            arrived: Mutex::new(0),
            all: Condvar::new(),
            timed_out: Mutex::new(false),
        });
        self.state().show_meeting = Some(meeting.clone());
        meeting
    }

    /// How many times the installed list was read (one `flatpak list` each).
    pub fn installed_reads(&self) -> usize {
        self.state().installed_reads
    }

    /// The apps `installed_metadata` was asked for, in order (one file read each).
    pub fn installed_metadata_reads(&self) -> Vec<String> {
        self.state().installed_metadata_reads.clone()
    }

    /// Every `write_override` so far: the app and the keyfile, in order.
    pub fn override_writes(&self) -> Vec<(String, String)> {
        self.state().override_writes.clone()
    }

    /// The next transactions of `id` resolve its operation without metadata.
    pub fn resolve_without_metadata(&self, id: &str) {
        self.state().resolved_without_metadata.push(id.to_owned());
    }

    /// The next transactions of `id` resolve its operation as skipped (and without metadata).
    pub fn resolve_skipped(&self, id: &str) {
        self.state().resolved_skipped.push(id.to_owned());
    }

    /// Every transaction of `app` also resolves `reference` (a runtime dependency or a related
    /// extension) from `remote`, deploying, after the app's own operation.
    pub fn with_related(self, app: &str, reference: &str, remote: &str) -> Self {
        self.state()
            .related
            .push((app.to_owned(), reference.to_owned(), remote.to_owned()));
        self
    }

    /// The transactions read these reserved refs (`ReservedRefs::parse` of the file's text).
    pub fn with_reserved(self, file: &str) -> Self {
        self.state().reserved = Some(ReservedRefs::parse(file).map_err(|e| e.to_string()));
        self
    }

    /// The transactions find the reserved refs unreadable (no file on the image).
    pub fn with_reserved_unreadable(self) -> Self {
        self.state().reserved = Some(Err("No such file or directory".to_owned()));
        self
    }
}

/// The machine the fake installs for.
const FAKE_ARCH: &str = "x86_64";

/// The commit an update of the fake brings (`with_update`).
const FAKE_UPDATE: &str = "1111111111111111111111111111111111111111111111111111111111111111";

/// An app as the fake installs it: branch `stable`, its first commit `c1`.
fn fake_installed(remote: &str, id: &str, size: u64) -> InstalledApp {
    InstalledApp {
        id: id.to_owned(),
        branch: "stable".to_owned(),
        remote: remote.to_owned(),
        installed_size: size,
        version: String::new(),
        commit: "c1".to_owned(),
    }
}

/// What `flatpak override <args>` makes of an override keyfile: each option replaces the entry
/// of the same name in its `[Context]` list (`--unshare=network` writes `shared=!network;`).
/// Other groups and keys stay as they are. Enough of Flatpak for the tests.
fn fake_override(keyfile: &str, args: &[String]) -> String {
    let mut groups: Vec<(String, Vec<(String, String)>)> = Vec::new();
    for line in keyfile.lines().map(str::trim).filter(|l| !l.is_empty()) {
        if let Some(name) = line.strip_prefix('[').and_then(|l| l.strip_suffix(']')) {
            groups.push((name.to_owned(), Vec::new()));
        } else if let (Some((key, value)), Some(group)) = (line.split_once('='), groups.last_mut())
        {
            group.1.push((key.to_owned(), value.to_owned()));
        }
    }
    if !groups.iter().any(|(g, _)| g == "Context") {
        groups.insert(0, ("Context".to_owned(), Vec::new()));
    }
    for arg in args {
        let Some((option, name)) = arg.split_once('=') else {
            continue;
        };
        let (key, negated) = match option {
            "--share" => ("shared", false),
            "--unshare" => ("shared", true),
            "--socket" => ("sockets", false),
            "--nosocket" => ("sockets", true),
            "--device" => ("devices", false),
            "--nodevice" => ("devices", true),
            "--filesystem" => ("filesystems", false),
            "--nofilesystem" => ("filesystems", true),
            _ => continue,
        };
        let Some((_, context)) = groups.iter_mut().find(|(g, _)| g == "Context") else {
            continue;
        };
        if !context.iter().any(|(k, _)| k == key) {
            context.push((key.to_owned(), String::new()));
        }
        let Some((_, value)) = context.iter_mut().find(|(k, _)| k == key) else {
            continue;
        };
        let mut items: Vec<String> = value
            .split(';')
            .filter(|i| !i.is_empty() && i.trim_start_matches('!') != name)
            .map(str::to_owned)
            .collect();
        items.push(if negated {
            format!("!{name}")
        } else {
            name.to_owned()
        });
        *value = items.iter().map(|i| format!("{i};")).collect();
    }
    let mut out = String::new();
    for (name, entries) in groups.iter().filter(|(_, e)| !e.is_empty()) {
        out.push_str(&format!("[{name}]\n"));
        for (key, value) in entries {
            out.push_str(&format!("{key}={value}\n"));
        }
    }
    out
}

impl Flatpak for FakeFlatpak {
    fn remote_apps(&self, remote: &str) -> Result<Vec<RemoteApp>, String> {
        let mut state = self.state();
        state.remote_reads += 1;
        if state.unreachable.contains(remote) {
            return Err("Could not connect to server".to_owned());
        }
        let of_it = state.available.iter().filter(|(name, _)| name == remote);
        Ok(of_it.map(|(_, app)| app.clone()).collect())
    }

    fn installed(&self) -> Result<Vec<InstalledApp>, String> {
        let mut state = self.state();
        state.installed_reads += 1;
        if state.installed_fails {
            return Err("flatpak list failed".to_owned());
        }
        let list = state.installed.clone();
        let hook = state.after_installed.take();
        drop(state);
        if let Some(hook) = hook {
            hook();
        }
        Ok(list)
    }

    fn updates(&self) -> Result<Vec<AvailableUpdate>, String> {
        let mut state = self.state();
        if state.updates_fail {
            return Err("Unable to connect".to_owned());
        }
        // As `flatpak remote-ls` prints a commit: its first 12 digits.
        let listed = |(id, commit): (&String, &String)| AvailableUpdate {
            id: id.clone(),
            commit: commit.chars().take(12).collect(),
        };
        let list = state.updates.iter().map(listed).collect();
        let hook = state.after_updates.take();
        drop(state);
        if let Some(hook) = hook {
            hook();
        }
        Ok(list)
    }

    fn remotes(&self) -> Result<Vec<RemoteInfo>, String> {
        Ok(self.state().remotes.clone())
    }

    fn appstream(&self, remote: &str) -> Option<Appstream> {
        let mut state = self.state();
        state.appstream_reads += 1;
        state.appstream.get(remote).map(|xml| Appstream {
            xml: Box::new(Cursor::new(xml.clone())),
            icon_base: format!("/icons/{remote}"),
        })
    }

    fn appstream_version(&self, remote: &str) -> Option<String> {
        self.state().appstream.get(remote).cloned()
    }

    fn metadata(&self, remote: &str, id: &str) -> Option<String> {
        let state = self.state();
        let there = !state.unreachable.contains(remote);
        there.then(|| state.metadata.get(id).cloned()).flatten()
    }

    fn installed_metadata(&self, id: &str) -> Option<String> {
        let mut state = self.state();
        state.installed_metadata_reads.push(id.to_owned());
        if !state.installed.iter().any(|a| a.id == id) {
            return None;
        }
        state
            .installed_metadata
            .get(id)
            .or_else(|| state.metadata.get(id))
            .cloned()
    }

    fn update_appstream(&self, remote: &str) -> Result<(), String> {
        let mut state = self.state();
        state.appstream_updates.push(remote.to_owned());
        if state.unreachable.contains(remote) {
            return Err("unable to connect".to_owned());
        }
        if let Some(fresh) = state.appstream_fresh.get(remote).cloned() {
            state.appstream.insert(remote.to_owned(), fresh);
        }
        // Flatpak's words for a remote that describes nothing (flatpak 1.18).
        if !state.appstream.contains_key(remote) {
            return Err(format!(
                "No such ref 'appstream2/x86_64' in remote {remote}"
            ));
        }
        Ok(())
    }

    fn run(
        &self,
        op: &Operation,
        cancel: &Cancel,
        progress: &mut dyn FnMut(Progress),
        ready: &mut Ready<'_>,
    ) -> Result<(), FlatpakError> {
        let (steps, total, failure, hook, resolved, reserved) = {
            let mut state = self.state();
            state.ran.push(op.clone());
            // As libflatpak: an install needs the ref in the remote; an update, a rollback and a
            // remove find the installed ref as `transaction.rs` does.
            let missing = match op {
                Operation::Install { id, .. } => {
                    (!state.available.iter().any(|(_, a)| a.id == *id))
                        .then(|| FlatpakError::Other(format!("error: {id} not found")))
                }
                Operation::Update { id }
                | Operation::Rollback { id, .. }
                | Operation::Uninstall { id, .. } => {
                    let refs: Vec<InstalledRef> = state
                        .installed
                        .iter()
                        .map(|a| InstalledRef {
                            id: a.id.clone(),
                            arch: FAKE_ARCH.to_owned(),
                            branch: a.branch.clone(),
                        })
                        .collect();
                    installed_ref_of(&refs, id, FAKE_ARCH).err()
                }
            };
            // As libflatpak's `ready`: the resolved operation of the app, with the metadata it is
            // about to deploy (the remote's; an app the test gave none has a bare one).
            let resolved = match op {
                Operation::Uninstall { .. } => Vec::new(),
                _ if missing.is_some() => Vec::new(),
                Operation::Install { id, .. }
                | Operation::Update { id }
                | Operation::Rollback { id, .. } => {
                    let remote = match op {
                        Operation::Install { remote, .. } => remote.clone(),
                        _ => state
                            .installed
                            .iter()
                            .find(|a| a.id == *id)
                            .map(|a| a.remote.clone())
                            .unwrap_or_default(),
                    };
                    let skipped = state.resolved_skipped.contains(id);
                    let metadata = (!skipped && !state.resolved_without_metadata.contains(id))
                        .then(|| {
                            state
                                .metadata
                                .get(id)
                                .cloned()
                                .unwrap_or_else(|| format!("[Application]\nname={id}\n"))
                        });
                    let mut ops = vec![ResolvedOp {
                        reference: format!("app/{id}/{FAKE_ARCH}/stable"),
                        remote,
                        deploys: true,
                        skipped,
                        metadata,
                        commit: match op {
                            Operation::Rollback { commit, .. } => commit.clone(),
                            _ => state.updates.get(id).cloned().unwrap_or_default(),
                        },
                    }];
                    ops.extend(state.related.iter().filter(|(app, ..)| app == id).map(
                        |(_, reference, remote)| ResolvedOp {
                            reference: reference.clone(),
                            remote: remote.clone(),
                            deploys: true,
                            skipped: false,
                            metadata: None,
                            commit: String::new(),
                        },
                    ));
                    ops
                }
            };
            let failure = state.fail_next.take().or(missing);
            let hook = state.cancel_hook.take();
            let reserved = state
                .reserved
                .clone()
                .unwrap_or_else(|| Ok(ReservedRefs::default()));
            (
                state.steps.clone(),
                state.total,
                failure,
                hook,
                resolved,
                reserved,
            )
        };
        reserved_refusal(reserved.as_ref().map_err(String::as_str), &resolved)
            .map_err(FlatpakError::Other)?;
        for deploy in deploys_of(op.app(), &resolved).map_err(FlatpakError::Other)? {
            if let Err(refusal) = ready(&deploy) {
                let hook = self.state().after_refusal.take();
                if let Some(hook) = hook {
                    hook();
                }
                return Err(refusal);
            }
        }
        if let Some(hook) = hook {
            cancel.on_cancel(hook);
        }
        let last = steps.len().saturating_sub(1);
        for (index, step) in steps.iter().enumerate() {
            progress(Progress {
                percent: step.percent,
                phase: op.phase(),
                bytes: step.bytes,
                total,
            });
            let hooks: Vec<_> = {
                let mut state = self.state();
                let (now, later) = std::mem::take(&mut state.at_step)
                    .into_iter()
                    .partition(|(at, _)| *at == index);
                state.at_step = later;
                now
            };
            for (_, hook) in hooks {
                hook();
            }
            if cancel.is_cancelled() {
                if index == last && self.state().deploys_before_cancel {
                    self.apply(op);
                }
                return Err(FlatpakError::Cancelled);
            }
        }
        if let Some(error) = failure {
            return Err(error);
        }
        self.apply(op);
        Ok(())
    }

    fn version(&self) -> Option<String> {
        self.state().version.clone()
    }

    fn show_override(&self, id: &str) -> Result<String, String> {
        let (shown, hook, meeting) = {
            let mut state = self.state();
            state.override_reads.push(id.to_owned());
            if state.override_fails {
                return Err("flatpak override failed".to_owned());
            }
            let shown = state.overrides.get(id).cloned().unwrap_or_default();
            (
                shown,
                state.after_show_override.take(),
                state.show_meeting.clone(),
            )
        };
        if let Some(meeting) = meeting {
            meeting.arrive();
        }
        if let Some(hook) = hook {
            hook();
        }
        Ok(shown)
    }

    fn overrides(&self) -> Result<BTreeMap<String, String>, String> {
        let state = self.state();
        if state.override_fails {
            return Err("the overrides cannot be read".to_owned());
        }
        Ok(state
            .overrides
            .iter()
            .map(|(id, keyfile)| (id.clone(), keyfile.clone()))
            .collect())
    }

    fn add_override(&self, id: &str, args: &[String]) -> Result<(), String> {
        let mut state = self.state();
        state
            .override_runs
            .push(ruya_flatpak::override_command(id, args));
        if state.override_fails {
            return Err("flatpak override failed".to_owned());
        }
        let now = fake_override(state.overrides.get(id).map_or("", String::as_str), args);
        state.overrides.insert(id.to_owned(), now);
        Ok(())
    }

    fn reset_override(&self, id: &str) -> Result<(), String> {
        let hook = self.state().at_reset_override.take();
        if let Some(hook) = hook {
            hook();
        }
        let mut state = self.state();
        state.override_runs.push(ruya_flatpak::reset_command(id));
        if state.override_fails {
            return Err("flatpak override failed".to_owned());
        }
        state.overrides.remove(id);
        Ok(())
    }

    fn write_override(&self, id: &str, keyfile: &str) -> Result<(), String> {
        let mut state = self.state();
        state
            .override_writes
            .push((id.to_owned(), keyfile.to_owned()));
        if state.override_fails || std::mem::take(&mut state.write_override_fails_once) {
            return Err("writing the override failed".to_owned());
        }
        if keyfile.is_empty() {
            state.overrides.remove(id);
        } else {
            state.overrides.insert(id.to_owned(), keyfile.to_owned());
        }
        Ok(())
    }

    fn add_remote(&self, name: &str, url: &str) -> Result<(), FlatpakError> {
        let mut state = self.state();
        if url.contains("unsigned") {
            return Err(FlatpakError::Signature(format!("{name}: {NO_KEY}")));
        }
        state.added.push((name.to_owned(), url.to_owned()));
        state.remotes.push(RemoteInfo {
            name: name.to_owned(),
            title: name.to_owned(),
            url: url.to_owned(),
            enabled: true,
            signed: true,
        });
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn op(reference: &str, deploys: bool, skipped: bool, metadata: Option<&str>) -> ResolvedOp {
        ResolvedOp {
            reference: reference.to_owned(),
            remote: "fedora".to_owned(),
            deploys,
            skipped,
            metadata: metadata.map(str::to_owned),
            commit: "c2".to_owned(),
        }
    }

    #[test]
    fn a_command_ends_within_its_limit_and_says_so() {
        let ask = [
            "remote-info",
            "--system",
            "--show-metadata",
            "flathub",
            "org.a.B",
        ];
        let (program, line) = limited(&ask);
        assert_eq!(program, "timeout");
        assert_eq!(line[..3], ["--kill-after=5", "60", "flatpak"]);
        assert_eq!(line[3..], ask);
        assert_eq!(limited(&["remote-ls", "flathub"]).1[1], "600");
        assert_eq!(limited(&["update", "--appstream"]).1[1], "600");

        assert_eq!(
            answer(&ask, Some(0), b"[Application]", b"a warning"),
            Ok("[Application]".into())
        );
        assert_eq!(
            answer(&ask, Some(1), b"half", b"error: no\n"),
            Err("error: no".into())
        );
        // It ended at the limit by itself, or was killed.
        for code in [Some(124), None] {
            let late = answer(&ask, code, b"half", b"");
            assert_eq!(
                late,
                Err("flatpak remote-info: no answer within 60 s".into())
            );
        }
    }

    #[test]
    fn the_floor_is_read_from_the_jobs_app_operations_only() {
        let app = "org.example.Game";
        let ops = [
            op("runtime/org.example.Platform/x86_64/1", true, false, None),
            op(
                "runtime/org.example.Game.Locale/x86_64/stable",
                true,
                false,
                None,
            ),
            op(
                "app/org.example.Game/x86_64/stable",
                true,
                false,
                Some("[Context]\n"),
            ),
        ];
        let deploy = Deploy {
            metadata: "[Context]\n".to_owned(),
            commit: "c2".to_owned(),
        };
        assert_eq!(deploys_of(app, &ops), Ok(vec![deploy]));
        // An uninstall deploys nothing, metadata or not.
        let gone = [op("app/org.example.Game/x86_64/stable", false, false, None)];
        assert_eq!(deploys_of(app, &gone), Ok(vec![]));
    }

    /// The image's reserved refs as the build writes them (ADR-048 A15 amendment (m)).
    const RESERVED: &str = "flathub org.freedesktop.Platform.GL.\n\
                            name org.fedoraproject.Platform.GL\n\
                            name org.ruyaos.Platform\n\
                            name org.ruyaos.RomManager\n\
                            prefix org.fedoraproject.Platform.GL.\n\
                            prefix org.ruyaos.Platform.\n";

    fn reserved() -> ReservedRefs {
        ReservedRefs::parse(RESERVED).expect("the sample parses")
    }

    fn from(reference: &str, remote: &str) -> ResolvedOp {
        ResolvedOp {
            remote: remote.to_owned(),
            ..op(reference, true, false, None)
        }
    }

    #[test]
    fn a_reserved_ref_in_any_operation_is_refused_by_name() {
        let r = reserved();
        let app = from("app/org.example.Game/x86_64/stable", "fedora");
        for (reserved_op, why) in [
            // The requested app itself, by a name line.
            (
                from("app/org.ruyaos.RomManager/x86_64/stable", "fedora"),
                "reserved for the image's own installation",
            ),
            // A runtime dependency, by a name line.
            (
                from("runtime/org.ruyaos.Platform/x86_64/0", "fedora"),
                "reserved for the image's own installation",
            ),
            // A related extension, by a prefix line (an owned point's extension).
            (
                from(
                    "runtime/org.fedoraproject.Platform.GL.default/x86_64/f44",
                    "flathub",
                ),
                "reserved for the image's own installation",
            ),
            // A shared point's extension from another remote than its owner.
            (
                from(
                    "runtime/org.freedesktop.Platform.GL.nvidia-x/x86_64/1.4",
                    "fedora",
                ),
                "come from flathub only",
            ),
        ] {
            let err = reserved_refusal(Ok(&r), &[app.clone(), reserved_op.clone()]).unwrap_err();
            assert!(
                err.contains(&reserved_op.reference) && err.contains(why),
                "{err}"
            );
        }
    }

    #[test]
    fn a_shared_points_ref_from_flathub_and_an_unrelated_ref_pass() {
        let r = reserved();
        let ops = [
            from("app/org.example.Game/x86_64/stable", "fedora"),
            from("runtime/org.freedesktop.Platform/x86_64/24.08", "flathub"),
            from(
                "runtime/org.freedesktop.Platform.GL.nvidia-x/x86_64/1.4",
                "flathub",
            ),
            from(
                "runtime/org.freedesktop.Platform.GL.default/x86_64/24.08",
                "flathub",
            ),
        ];
        assert_eq!(reserved_refusal(Ok(&r), &ops), Ok(()));
        assert_eq!(reserved_refusal(Ok(&ReservedRefs::default()), &ops), Ok(()));
    }

    #[test]
    fn what_deploys_nothing_is_not_held_to_the_reserved_refs() {
        let r = reserved();
        let gone = op(
            "app/org.ruyaos.RomManager/x86_64/stable",
            false,
            false,
            None,
        );
        let skipped = op("runtime/org.ruyaos.Platform/x86_64/0", true, true, None);
        assert_eq!(
            reserved_refusal(Ok(&r), &[gone.clone(), skipped.clone()]),
            Ok(())
        );
        // An uninstall runs without the file; a deploy does not (fail closed).
        assert_eq!(reserved_refusal(Err("no file"), &[gone]), Ok(()));
        let err = reserved_refusal(
            Err("No such file or directory"),
            &[from("app/org.example.Game/x86_64/stable", "flathub")],
        )
        .unwrap_err();
        assert!(
            err.contains("app/org.example.Game/x86_64/stable")
                && err.contains("reserved refs cannot be read (No such file or directory)"),
            "{err}"
        );
        // A deploy whose ref cannot be read is refused, not let through.
        let err = reserved_refusal(Ok(&r), &[from("", "fedora")]).unwrap_err();
        assert!(err.contains("not a ref"), "{err}");
    }

    #[test]
    fn a_skipped_operation_passes_and_a_missing_metadata_fails() {
        let app = "org.example.Game";
        let skipped = [op("app/org.example.Game/x86_64/stable", true, true, None)];
        assert_eq!(deploys_of(app, &skipped), Ok(vec![]));
        let missing = [op("app/org.example.Game/x86_64/stable", true, false, None)];
        let err = deploys_of(app, &missing).unwrap_err();
        assert!(err.contains("metadata") && err.contains(app), "{err}");
    }

    #[test]
    fn another_app_in_the_transaction_fails_it() {
        let ops = [
            op("app/org.example.Game/x86_64/stable", true, false, Some("")),
            op("app/org.example.Gamex/x86_64/stable", true, false, Some("")),
        ];
        let err = deploys_of("org.example.Game", &ops).unwrap_err();
        assert!(err.contains("org.example.Gamex"), "{err}");
    }

    #[test]
    fn a_cancel_reaches_a_hook_registered_before_or_after_it() {
        use std::sync::atomic::{AtomicU32, Ordering};
        let hits = Arc::new(AtomicU32::new(0));
        let cancel = Cancel::new();
        let h = hits.clone();
        cancel.on_cancel(Box::new(move || {
            h.fetch_add(1, Ordering::SeqCst);
        }));
        assert!(!cancel.is_cancelled());
        cancel.cancel();
        cancel.cancel();
        assert!(cancel.is_cancelled());
        assert_eq!(
            hits.load(Ordering::SeqCst),
            1,
            "once, however often it is asked"
        );
        // A transaction that registers after the cancel stops at once.
        let late = Arc::new(AtomicU32::new(0));
        let l = late.clone();
        cancel.on_cancel(Box::new(move || {
            l.fetch_add(1, Ordering::SeqCst);
        }));
        assert_eq!(late.load(Ordering::SeqCst), 1);
        assert_eq!(FlatpakError::Cancelled.job_status(), JobStatus::Cancelled);
    }

    /// A 300 MB runtime then a 10 MB app: the runtime's end is 96 %, not half (RUY-28 round 2).
    #[test]
    fn the_percent_is_weighted_by_download_size() {
        let mut t = Tally::default();
        t.ready(&[300_000_000, 10_000_000]);
        t.start_operation(300_000_000, Phase::Download);
        t.transferred(150_000_000);
        let half = t.report(50);
        assert_eq!(
            (half.percent, half.bytes, half.total),
            (48, 150_000_000, 310_000_000)
        );
        assert_eq!(half.phase, Phase::Download);
        t.transferred(300_000_000);
        assert_eq!(
            t.report(90).phase,
            Phase::Install,
            "its bytes are in: it deploys"
        );
        t.operation_done();
        t.start_operation(10_000_000, Phase::Download);
        let next = t.report(0);
        assert_eq!((next.percent, next.bytes), (96, 300_000_000));
        t.transferred(10_000_000);
        t.operation_done();
        assert_eq!(t.report(100).percent, 100);
    }

    #[test]
    fn without_sizes_the_percent_counts_operations() {
        let mut t = Tally::default();
        t.ready(&[0, 0]);
        t.start_operation(0, Phase::Remove);
        assert_eq!(t.report(50).percent, 25);
        t.operation_done();
        t.start_operation(0, Phase::Remove);
        assert_eq!(
            (t.report(0).percent, t.report(0).phase),
            (50, Phase::Remove)
        );
        assert_eq!(
            Tally::default().report(150).percent,
            100,
            "clamped, before ready too"
        );
    }

    /// libflatpak runs the cancellable's handlers inside `g_cancellable_cancel`, and the
    /// transaction thread can wait for them in `g_cancellable_disconnect`: the hook never runs
    /// with the token's lock held, whether the cancel comes before or after it is registered.
    #[test]
    fn the_hook_runs_outside_the_tokens_lock() {
        use std::sync::atomic::{AtomicBool, Ordering};
        for cancel_first in [false, true] {
            let cancel = Cancel::new();
            let free = Arc::new(AtomicBool::new(false));
            if cancel_first {
                cancel.cancel();
            }
            let (c, f) = (cancel.clone(), free.clone());
            cancel.on_cancel(Box::new(move || {
                f.store(c.inner.try_lock().is_ok(), Ordering::SeqCst);
            }));
            if !cancel_first {
                cancel.cancel();
            }
            assert!(free.load(Ordering::SeqCst), "cancel first: {cancel_first}");
        }
    }

    #[test]
    fn every_error_kind_maps_to_its_job_status() {
        let cases = [
            ("error: No space left on device", JobStatus::DiskFull),
            ("error: GPG verification enabled, but no signatures found", JobStatus::Signature),
            ("error: Commit has no requested ref; signature invalid", JobStatus::Signature),
            ("error: Unable to connect to example.org: Could not resolve hostname", JobStatus::Network),
            ("error: Server returned status 503: Service Unavailable", JobStatus::Network),
            (
                "error: The application org.x.App requires the runtime org.x.Platform/x86_64/1 which was not found",
                JobStatus::MissingRuntime,
            ),
            ("error: Something odd happened", JobStatus::Failed),
            ("", JobStatus::Failed),
        ];
        for (text, want) in cases {
            assert_eq!(classify_error(text).job_status(), want, "{text:?}");
        }
    }

    #[test]
    fn a_connection_curl_lost_is_the_network() {
        // The message formats of Flatpak 1.18 and OSTree 2026.4 with the texts of curl_easy_strerror (libcurl 8.18; the
        // "Couldn't" ones are older libcurl's).
        let summary = "While fetching https://dl.flathub.org/repo/summary.idx";
        let pull = "While pulling app/org.x.App/x86_64/stable from remote flathub: While fetching https://dl.flathub.org/repo/objects/ab/cd.filez";
        for lost in [
            "[5] Could not resolve proxy name",
            "[6] Could not resolve hostname",
            "[6] Couldn't resolve host name",
            "[7] Could not connect to server",
            "[7] Couldn't connect to server",
            "[16] Error in the HTTP2 framing layer",
            "[18] Transferred a partial file",
            "[28] Timeout was reached",
            "[35] SSL connect error",
            "[52] Server returned nothing (no headers, no data)",
            "[55] Failed sending data to the peer",
            "[56] Failure when receiving data from the peer",
            "[92] Stream error in the HTTP/2 framing layer",
        ] {
            for before in [summary, pull] {
                let text = format!("{before}: {lost}");
                let error = classify_error(&text);
                assert_eq!(error.job_status(), JobStatus::Network, "{text}");
                assert_eq!(error.detail(), text);
            }
        }
        for other in [
            "[23] Failed writing received data to disk/application",
            "[60] SSL peer certificate or SSH remote key was not OK",
        ] {
            let text = format!("{pull}: {other}");
            assert_eq!(
                classify_error(&text).job_status(),
                JobStatus::Failed,
                "{text}"
            );
        }
    }

    #[test]
    fn other_errors_keep_the_last_line_only() {
        let FlatpakError::Other(line) = classify_error("warning: x\nerror: it broke\n") else {
            panic!("not Other");
        };
        assert_eq!(line, "error: it broke");
    }

    #[test]
    fn an_unmapped_error_always_has_a_readable_reason() {
        // RUY-679: a missing remote has no mapping and must not end as reason="".
        let FlatpakError::Other(line) =
            classify_error("error: Remote \"ruyaos-session-test\" not found\n\n  \n")
        else {
            panic!("not Other");
        };
        assert_eq!(line, "error: Remote \"ruyaos-session-test\" not found");
        for silent in ["", "\n\n", "  \r\n\x1b\n"] {
            let FlatpakError::Other(line) = classify_error(silent) else {
                panic!("not Other");
            };
            assert!(!line.is_empty(), "{silent:?} gave an empty reason");
        }
    }

    #[test]
    fn every_classified_error_keeps_flatpaks_words() {
        // RUY-1316: a failed job carries the error text whatever its status.
        for text in [
            "error: No space left on device",
            "error: GPG verification enabled, but no signatures found",
            "error: Unable to connect to example.org",
            "error: The application requires the runtime org.x.Platform which was not found",
            "error: Ref app/org.x.Y/x86_64/master not installed",
        ] {
            let error = classify_error(&format!("{text}\n"));
            assert_eq!(error.detail(), text, "{error:?}");
        }
        assert!(!FlatpakError::Other(String::new()).detail().is_empty());
        assert_eq!(
            FlatpakError::Cancelled.detail(),
            "",
            "a cancel is no failure"
        );
    }

    fn installed(id: &str, arch: &str, branch: &str) -> InstalledRef {
        InstalledRef {
            id: id.to_owned(),
            arch: arch.to_owned(),
            branch: branch.to_owned(),
        }
    }

    #[test]
    fn the_installed_ref_is_found_by_id_whatever_its_branch() {
        // RUY-1316: libflatpak's lookup with no branch means `master`; a `stable` app was missed.
        let refs = [
            installed("org.x.Stable", "x86_64", "stable"),
            installed("org.x.Master", "x86_64", "master"),
            installed("org.x.Stable.Locale", "x86_64", "stable"),
        ];
        assert_eq!(
            installed_ref_of(&refs, "org.x.Stable", "x86_64"),
            Ok("app/org.x.Stable/x86_64/stable".to_owned())
        );
        assert_eq!(
            installed_ref_of(&refs, "org.x.Master", "x86_64"),
            Ok("app/org.x.Master/x86_64/master".to_owned())
        );
    }

    #[test]
    fn the_installed_ref_prefers_the_machines_arch_and_refuses_a_guess() {
        let refs = [
            installed("org.x.Y", "i386", "stable"),
            installed("org.x.Y", "x86_64", "stable"),
            installed("org.x.Old", "i386", "stable"),
            installed("org.x.Two", "x86_64", "stable"),
            installed("org.x.Two", "x86_64", "beta"),
        ];
        assert_eq!(
            installed_ref_of(&refs, "org.x.Y", "x86_64"),
            Ok("app/org.x.Y/x86_64/stable".to_owned())
        );
        assert_eq!(
            installed_ref_of(&refs, "org.x.Old", "x86_64"),
            Ok("app/org.x.Old/i386/stable".to_owned()),
            "only another arch: that one"
        );
        let Err(two) = installed_ref_of(&refs, "org.x.Two", "x86_64") else {
            panic!("two branches are no single ref");
        };
        assert_eq!(
            two.detail(),
            "app org.x.Two is installed more than once: \
             app/org.x.Two/x86_64/stable, app/org.x.Two/x86_64/beta"
        );
        let Err(none) = installed_ref_of(&refs, "org.x.Gone", "x86_64") else {
            panic!("not installed");
        };
        assert_eq!(
            (none.job_status(), none.detail()),
            (JobStatus::Failed, "app org.x.Gone is not installed")
        );
    }

    #[test]
    fn sizes() {
        assert_eq!(parse_size("12.3\u{a0}MB"), 12_300_000);
        assert_eq!(parse_size("512 bytes"), 512);
        assert_eq!(parse_size("1.5 GB"), 1_500_000_000);
        assert_eq!(parse_size("3 kB"), 3000);
        assert_eq!(parse_size("2,5 MB"), 2_500_000);
        assert_eq!(parse_size(""), 0);
        assert_eq!(parse_size("many"), 0);
    }

    #[test]
    fn remote_ls_dedupes_branches_preferring_stable() {
        let out =
            "org.a.One\tbeta\t1 MB\norg.a.One\tstable\t2 MB\norg.a.Two\tstable\t5 kB\n\nshort\n";
        let apps = parse_remote_ls(out);
        assert_eq!(apps.len(), 2);
        assert_eq!(apps[0].branch, "stable");
        assert_eq!(apps[0].installed_size, 2_000_000);
        assert_eq!(apps[1].id, "org.a.Two");
    }

    #[test]
    fn remote_ls_reads_the_download_size_column() {
        let out = "org.a.One\tstable\t2 MB\t1.5 MB\norg.a.Two\tstable\t5 kB\t\norg.a.Three\tstable\t5 kB\n";
        let apps = parse_remote_ls(out);
        assert_eq!(apps[0].download_size, 1_500_000);
        assert_eq!(apps[1].download_size, 0, "empty column: unknown");
        assert_eq!(apps[2].download_size, 0, "no column: unknown");
    }

    #[test]
    fn installed_reads_the_version_column() {
        let apps = parse_installed(
            "org.a.One\tstable\truya\t3 MB\t1.4.2\t5a3c9e0b7d21\norg.a.Two\tstable\truya\t3 MB\t\t8e1f\norg.a.Three\tstable\truya\t3 MB\n",
        );
        assert_eq!(apps[0].version, "1.4.2");
        assert_eq!(apps[1].version, "");
        assert_eq!(apps[2].version, "");
        assert_eq!(
            (
                apps[0].commit.as_str(),
                apps[1].commit.as_str(),
                apps[2].commit.as_str()
            ),
            ("5a3c9e0b7d21", "8e1f", ""),
            "the active commit after the version, whether or not there is one"
        );
    }

    #[test]
    fn installed_ids_and_remotes() {
        let apps = parse_installed("org.a.One\tstable\truya\t3 MB\n");
        assert_eq!(apps[0].remote, "ruya");
        // The second column is the commit's first digits; a row without it is still an update.
        let updates = parse_updates("org.a.One\t0123456789ab\norg.a.Two\n\n");
        assert_eq!(updates.len(), 2);
        assert_eq!(updates[0].id, "org.a.One");
        assert!(updates[0].is_commit("0123456789abcdef"));
        assert!(!updates[0].is_commit("1123456789abcdef"));
        assert_eq!(updates[1].id, "org.a.Two");
        assert!(!updates[1].is_commit("0123456789abcdef"), "not known");
        let remotes = parse_remotes(
            "ruya\tRuyaOS\thttps://ruyaos.org/r\tsystem\nflathub\t\thttps://dl.flathub.org/repo/\tsystem,disabled\n\
             raw\tRaw\t\tsystem,no-gpg-verify\n",
        );
        assert_eq!(
            remotes[0],
            RemoteInfo {
                name: "ruya".into(),
                title: "RuyaOS".into(),
                url: "https://ruyaos.org/r".into(),
                enabled: true,
                signed: true
            }
        );
        assert_eq!(remotes[1].title, "flathub", "no title: the name");
        assert!(!remotes[1].enabled);
        assert!(!remotes[2].signed);
    }
}
