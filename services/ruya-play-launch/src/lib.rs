//! `ruya-play-launch`: the program every installed `.play` app starts with
//! (`command=/app/launcher/bin/ruya-play-launch`, ADR-037 and ADR-038, 05 §6.3).
//!
//! Inside the game's sandbox, as the profile user, it
//! 1. re-reads `/app/play.files` and `/app/play.json` with the format crate's parsers
//!    ([`load`]; untrusted even after install, but no full `validate`: `/app` also holds the OS's
//!    folders and a content pass would hash gigabytes at every launch),
//! 2. finds the OS's runners under `/app/runners` ([`runners::scan`]),
//! 3. gets the player's ROM through the ROM door when the launch needs `${rom}`
//!    ([`plan::rom_needed`], [`rom::fetch`] through [`door::DoorClient`]; ADR-039 amendment 2),
//! 4. decides the command ([`plan::plan`], pure, through `resolve::resolve`),
//! 5. makes or updates the game tree of `run.writable` ([`game`], ADR-040), prepares the prefix
//!    and runs the setup steps ([`prepare`]), keeping the status file ([`state`]) up to date,
//! 6. and starts the game, never through a shell: a native game, an emulator or an engine
//!    replaces the launcher (`exec`), one under Wine or Proton is run and waited for
//!    (`supervise`, [`windows`]).
//!
//! Every effect goes through [`os::LaunchOs`]; a failure is one sentence ([`Failure`]) the shell
//! shows.

pub mod door;
pub mod fake;
pub mod game;
#[cfg(target_os = "linux")]
pub mod linux;
pub mod os;
pub mod plan;
pub mod rom;
pub mod runners;
pub mod state;
#[cfg(target_os = "linux")]
pub mod supervise;
pub mod tail;
pub mod windows;

use door::DoorClient;
use os::{join, AppSource, Command, Exit, Kind, LaunchOs, NotFollowed};
use plan::{Action, Inputs, Plan, PrefixPlan, PrefixWork, Rebuild, SetupRun};
use ruya_play_format::limits::{MAX_MANIFEST_BYTES, MAX_TABLE_BYTES};
use ruya_play_format::manifest::{parse_manifest, Manifest};
use ruya_play_format::problem::Problems;
use ruya_play_format::resolve::Override;
use ruya_play_format::runner::{bundled_runners, prefix_rel, BundledRunner, PREFIX_RELS};
use ruya_play_format::state::{launch_codes, EXIT_LAUNCHER_FAILED};
use ruya_play_format::table::{parse_table, FileEntry, TableIndex};
use state::{backups, PrefixRecord, Sets, SetupFailure, State, NO_PREFIX, UNNAMED_BACKUPS};
use std::collections::{BTreeMap, BTreeSet};
use std::fmt;
use std::time::Duration;
use windows::{Server, Wine, REGISTRY};

/// How long the setup steps of one launch may take, each, and the first program of a new prefix,
/// while which the runner fills it (05 §6.3).
pub const SETUP_TIMEOUT: Duration = Duration::from_secs(10 * 60);

/// The exit status of the launcher's `work`: the status of the game it ran, or, when the game could
/// not be started (none), [`EXIT_LAUNCHER_FAILED`], also for a panic, whose own status (101) a
/// package may declare a normal end of its game.
pub fn launcher_status(work: impl FnOnce() -> Option<u8> + std::panic::UnwindSafe) -> u8 {
    // The panic hook has said what happened on stderr.
    std::panic::catch_unwind(work)
        .ok()
        .flatten()
        .unwrap_or(EXIT_LAUNCHER_FAILED)
}

/// The game, ready to start.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Game {
    /// What starts it.
    pub command: Command,
    /// For one that runs under Wine or Proton ([`windows`]): what is known of that Wine.
    pub windows: Option<windows::Wine>,
    /// The statuses its package declares a normal end (`run.exit_codes`).
    pub exit_ok: BTreeSet<u8>,
}

/// Why the game does not start: a stable code and one sentence for the player.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Failure {
    /// A dotted code (`launch.*`, `resolve.*`, or a format problem's code).
    pub code: String,
    /// One English sentence.
    pub message: String,
    /// The code of the closed list ([`launch_codes`]) the status file gets for this failure, for
    /// the player; none when the player can do nothing about it (ADR-060 amendment 2).
    pub player_code: Option<&'static str>,
}

impl Failure {
    /// A failure with `code` and `message`.
    pub fn new(code: &str, message: impl Into<String>) -> Self {
        Failure {
            code: code.to_string(),
            message: message.into(),
            player_code: player_code(code),
        }
    }

    /// This failure, coming from `e`: a full disk is what the player hears, whatever failed.
    fn caused_by(mut self, e: &std::io::Error) -> Self {
        if e.kind() == std::io::ErrorKind::StorageFull {
            self.player_code = Some(launch_codes::NO_SPACE);
        }
        self
    }
}

/// The closed list's word for a failure's `code`: itself when it is on the list, `no_runner` for
/// a resolution or a runner that fails, none for everything else (our faults and the developer's).
fn player_code(code: &str) -> Option<&'static str> {
    if code.starts_with("resolve.")
        || matches!(code, "launch.runner_missing" | "launch.runner_kind")
    {
        return Some(launch_codes::NO_RUNNER);
    }
    launch_codes::ALL.into_iter().find(|c| *c == code)
}

impl fmt::Display for Failure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

/// A runner choice by its name, `package`, `bundled` or `system`: what `--runner=` takes and what
/// ruya-library stores per game (Library1 `SetRunnerChoice`). Anything else is none.
pub fn parse_choice(name: &str) -> Option<Override> {
    CHOICES.iter().find(|(n, _)| *n == name).map(|(_, o)| *o)
}

/// The three choices by name: the one list `parse_choice` and `runner_arg` read.
const CHOICES: [(&str, Override); 3] = [
    ("package", Override::PackageDefault),
    ("bundled", Override::Bundled),
    ("system", Override::System),
];

/// The launcher's argument that carries a runner choice (`--runner=<name>`).
const RUNNER_ARG: &str = "--runner=";

/// The argument that makes the launcher use `choice`, as [`parse_args`] reads it back: none for
/// the package's default, which is also what the launcher does with no argument. What
/// ruya-session puts after the app id (RUY-904).
pub fn runner_arg(choice: Override) -> Option<String> {
    if choice == Override::PackageDefault {
        return None;
    }
    CHOICES
        .iter()
        .find(|(_, o)| *o == choice)
        .map(|(name, _)| format!("{RUNNER_ARG}{name}"))
}

/// The player's runner choice from the arguments: none, or one `--runner=package|bundled|system`
/// (added by ruya-session from ruya-library's per-game choice). Anything else is refused.
pub fn parse_args(args: &[String]) -> Result<Override, Failure> {
    let mut over = None;
    for a in args {
        let choice = match a.strip_prefix(RUNNER_ARG).and_then(parse_choice) {
            Some(choice) => choice,
            None => {
                return Err(Failure::new(
                    "launch.argument",
                    "The launcher was started with an argument it does not know.",
                ))
            }
        };
        if over.replace(choice).is_some() {
            return Err(Failure::new(
                "launch.argument",
                "The launcher was given the runner choice twice.",
            ));
        }
    }
    Ok(over.unwrap_or(Override::PackageDefault))
}

/// The package as installed: its manifest and the runner of each bundled copy.
#[derive(Debug, Clone)]
pub struct Loaded {
    /// The checked `play.json`.
    pub manifest: Manifest,
    /// The runner of each bundled copy, by component id.
    pub bundled: BTreeMap<String, BundledRunner>,
    /// The checked `play.files`: what the game tree of `run.writable` is made from.
    pub files: Vec<FileEntry>,
}

fn damaged(problems: Problems) -> Failure {
    let list = problems.finish();
    let first = list
        .first()
        .map_or_else(|| "unknown".to_string(), |p| p.to_string());
    Failure::new(
        list.first().map_or("launch.damaged", |p| p.code.as_str()),
        format!("This game's files are damaged ({first}); reinstall it."),
    )
}

/// Re-read and check `/app/play.files` and `/app/play.json` (the table first, as `validate`
/// does), then each bundled copy's `runner.json`. Packages are checked for their tier at install;
/// here the reserved-id rule is lifted (`official`), since an official package is installed too.
pub fn load(os: &dyn LaunchOs) -> Result<Loaded, Failure> {
    load_from(os, plan::APP)
}

/// [`load`] for the package tree at `root`: `/app` for the launcher, a deployment's `files/` for
/// the library's dry run ([`dry_run`]).
pub fn load_from(os: &dyn LaunchOs, root: &str) -> Result<Loaded, Failure> {
    let src = AppSource::new(os, root);
    let mut problems = Problems::new();
    let read = |path: &str, limit: u64| {
        ruya_play_format::read_small(&src, path, limit).map_err(|e| {
            let p = e.into_problem(path);
            Failure::new(
                &p.code,
                format!(
                    "This game's {path} cannot be read ({}); reinstall it.",
                    p.message
                ),
            )
        })
    };
    let table_bytes = read("play.files", MAX_TABLE_BYTES)?;
    if table_bytes.len() as u64 > MAX_TABLE_BYTES {
        problems.add(
            ruya_play_format::codes::TABLE_TOO_BIG,
            "play.files",
            "play.files is too big.",
        );
        return Err(damaged(problems));
    }
    let files = parse_table(&table_bytes, &mut problems);
    drop(table_bytes);
    if !problems.is_empty() {
        return Err(damaged(problems));
    }
    let index = TableIndex::new(&files);
    let manifest_bytes = read("play.json", MAX_MANIFEST_BYTES)?;
    let manifest = parse_manifest(&manifest_bytes, &files, &index, true, &mut problems);
    let Some(manifest) = manifest.filter(|_| problems.is_empty()) else {
        return Err(damaged(problems));
    };
    let bundled = bundled_runners(&src, &manifest, &index, &mut problems);
    if !problems.is_empty() {
        return Err(damaged(problems));
    }
    Ok(Loaded {
        manifest,
        bundled,
        files,
    })
}

/// What the launcher would run the game with, decided without starting anything.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DryRun {
    /// The runner of `run.component`; none for a native game.
    pub runner: Option<plan::Root>,
}

/// The launcher's own resolution with other roots (RUY-903): the package tree at `package` (a
/// deployment's `files/` instead of `/app`) and the OS's runners under `runners` (the image's
/// `/usr/lib/ruyaos/play/runners` instead of `/app/runners`), with the choice `over` the launch
/// would get as `--runner` ([`parse_args`]; RUY-959). The same [`load_from`],
/// [`runners::scan_in`] and [`plan::pick_runners`] the launch runs, so the library tells the
/// player what the launch will say. A failure is the sentence the launch would show.
pub fn dry_run(
    os: &dyn LaunchOs,
    package: &str,
    runners: &str,
    over: Override,
) -> Result<DryRun, Failure> {
    dry_run_loaded(os, &load_from(os, package)?, runners, over)
}

/// [`dry_run`] of a package already loaded ([`load_from`]): the library reads a deployment once
/// for both the resolution and its `requires.rom` (RUY-1985).
pub fn dry_run_loaded(
    os: &dyn LaunchOs,
    loaded: &Loaded,
    runners: &str,
    over: Override,
) -> Result<DryRun, Failure> {
    let system = runners::scan_in(os, runners);
    let (mut roots, _notes) = plan::pick_runners(&loaded.manifest, &loaded.bundled, &system, over)?;
    let runner = loaded
        .manifest
        .run
        .component
        .as_ref()
        .and_then(|id| roots.remove(id));
    Ok(DryRun { runner })
}

/// Everything before the game starts: load, find runners, get the player's ROM through `door` when the
/// launch needs it, plan, prepare the prefix, run the setup steps, write the status file. Returns
/// the game. A failure the player can act on leaves its code in the status file: here,
/// and nowhere else (ADR-060 amendment 2).
pub fn prepare(
    os: &mut dyn LaunchOs,
    door: &mut dyn DoorClient,
    args: &[String],
    base_env: &BTreeMap<String, String>,
) -> Result<Game, Failure> {
    steps(os, door, args, base_env).inspect_err(|f| {
        if let Some(code) = f.player_code {
            leave_code(os, base_env, code);
        }
    })
}

/// Set `code` in the status file as it is now, with no declared exit codes. A file that cannot be
/// read is not written over, and one that cannot be written leaves no code.
fn leave_code(os: &mut dyn LaunchOs, base_env: &BTreeMap<String, String>, code: &str) {
    let Ok(data) = plan::env_dir(base_env, "XDG_DATA_HOME") else {
        return;
    };
    match state::read(os, &data) {
        Ok(mut state) => {
            state.launch_failed = Some(code.to_string());
            state.exit_ok.clear();
            if let Err(e) = save(os, &data, &state) {
                os.log(&e.message);
            }
        }
        Err(e) => os.log(&format!("The game's status file cannot be read ({e}).")),
    }
}

fn steps(
    os: &mut dyn LaunchOs,
    door: &mut dyn DoorClient,
    args: &[String],
    base_env: &BTreeMap<String, String>,
) -> Result<Game, Failure> {
    let over = parse_args(args)?;
    // Whatever stops the package from being read, the player's way out is to reinstall it.
    let loaded = load(os).map_err(|f| Failure {
        player_code: Some(launch_codes::DAMAGED),
        ..f
    })?;
    let system = runners::scan(os);
    let data = plan::env_dir(base_env, "XDG_DATA_HOME")?;
    let mut state = state::read(os, &data).map_err(|e| {
        io_failure(
            "launch.state",
            "The game's status file cannot be checked",
            &e,
        )
    })?;
    // The last launch's codes, so that no save of this one carries them (ADR-060): the save before
    // the start names this game's normal ends, `leave_code` this launch's failure.
    state.exit_ok.clear();
    state.launch_failed = None;
    let prefix_exists = turn_to_runner(os, &data, &loaded.manifest, &mut state)?;
    let rom = match loaded.manifest.requires.rom.first() {
        Some(need) if plan::rom_needed(&loaded.manifest, &state, prefix_exists) => {
            Some(rom::fetch(os, door, need, base_env)?)
        }
        // Without requires.rom the format refuses `${rom}` (an old package's would fail in the
        // plan with launch.placeholder).
        _ => None,
    };
    let plan = plan::plan(&Inputs {
        manifest: &loaded.manifest,
        bundled: &loaded.bundled,
        system: &system,
        over,
        base_env,
        state: &state,
        prefix_exists,
        rom: rom.as_deref(),
    })?;
    for n in &plan.notes {
        os.log(n);
    }
    if let Some(r) = &plan.runner {
        os.log(&format!(
            "runner {} {} ({}) for {}",
            r.family, r.version, r.source, r.component
        ));
    }
    game::ensure(
        os,
        plan::APP,
        &loaded.manifest,
        &loaded.files,
        &plan.data,
        &mut state,
    )?;
    apply(os, &plan, &mut state)?;
    state.runner = plan.runner.clone();
    state.exit_ok = loaded.manifest.run.exit_ok.clone();
    save(os, &plan.data, &state)?;
    Ok(Game {
        windows: plan.server.zip(plan.prefix).map(|(server, p)| Wine {
            server,
            data: plan.data,
            prefix: p.rel,
        }),
        command: plan.command,
        exit_ok: state.exit_ok,
    })
}

/// Whether `rel` below `data` is a folder and every folder above it is one too. A file or a link on
/// the way is something of the game's, and no prefix of the launcher's; any other error is one.
fn real_folder(os: &dyn LaunchOs, data: &str, rel: &str) -> std::io::Result<bool> {
    let above = rel.match_indices('/').map(|(at, _)| &rel[..at]);
    for folder in above.chain([rel]) {
        if os.kind(data, folder)? != Some(Kind::Dir) {
            return Ok(false);
        }
    }
    Ok(true)
}

/// Give the one record of a status file from before the records had names its folder
/// ([`State::adopt`]), and move the backup a rebuild was cut with to that folder's name. Cut before
/// it is saved, the next launch does it again: the file still says the same, and the move is done
/// or not.
fn adopt(
    os: &mut dyn LaunchOs,
    data: &str,
    m: &Manifest,
    now: Option<&str>,
    state: &mut State,
) -> Result<(), Failure> {
    let fail = |e: std::io::Error| {
        io_failure("launch.prefix", "The game's prefixes cannot be checked", &e)
    };
    let mut there = Vec::new();
    for rel in PREFIX_RELS {
        let is_there = if now == Some(rel) {
            os.kind(data, rel).map_err(fail)?.is_some()
        } else {
            real_folder(os, data, rel).map_err(fail)?
        };
        if is_there {
            there.push(rel);
        }
    }
    let epoch = m.run.prefix.as_ref().map_or(0, |p| p.epoch);
    state.adopt(now.unwrap_or(NO_PREFIX), &there, epoch);
    if let (Some(owner), Some(n)) = (&state.folder, state.prefix.backup_of) {
        let (from, to) = (UNNAMED_BACKUPS.path(n), backups(owner).path(n));
        if os.kind(data, &from).map_err(fail)?.is_some() {
            os.remove(data, &to).map_err(fail)?;
            os.rename(data, &from, data, &to).map_err(fail)?;
        }
    }
    Ok(())
}

/// Turn `state` to the record of the folder of `m`'s runner; whether that prefix is there. A turn is
/// saved before anything of the package runs: the file names the prefix in use, whenever the launch
/// is cut.
fn turn_to_runner(
    os: &mut dyn LaunchOs,
    data: &str,
    m: &Manifest,
    state: &mut State,
) -> Result<bool, Failure> {
    let now = prefix_rel(&m.run.runner);
    let before = state.folder.clone();
    if before.is_none() {
        adopt(os, data, m, now, state)?;
    }
    state.turn_to(now.unwrap_or(NO_PREFIX));
    let nothing_known = state.prefix == PrefixRecord::default() && state.others.is_empty();
    if before != state.folder && !nothing_known {
        save(os, data, state)?;
    }
    match now {
        Some(rel) => os
            .kind(data, rel)
            .map(|kind| kind.is_some())
            .map_err(|e| io_failure("launch.prefix", "The game's prefix cannot be checked", &e)),
        None => Ok(false),
    }
}

pub(crate) fn save(os: &mut dyn LaunchOs, data: &str, state: &State) -> Result<(), Failure> {
    state::write(state, os, data).map_err(|e| {
        Failure::new(
            "launch.state",
            format!("The game's status file cannot be written ({e})."),
        )
        .caused_by(&e)
    })
}

fn io_failure(code: &str, what: &str, e: &std::io::Error) -> Failure {
    Failure::new(code, format!("{what} ({e}).")).caused_by(e)
}

/// Run the plan's actions in order, saving the status file after each one that changes it.
fn apply(os: &mut dyn LaunchOs, plan: &Plan, state: &mut State) -> Result<(), Failure> {
    let data = plan.data.as_str();
    for action in &plan.actions {
        match action {
            Action::MakeDirs(dirs) => {
                for d in dirs {
                    os.make_dirs(data, d).map_err(|e| {
                        io_failure(
                            "launch.prefix",
                            "The game's data folder cannot be prepared",
                            &e,
                        )
                    })?;
                }
            }
            Action::Prefix { work, complete } => {
                let (Some(p), Some(server)) = (&plan.prefix, &plan.server) else {
                    continue;
                };
                make_prefix(os, data, p, work, (complete, server), state)?;
            }
            Action::Setup(step) => {
                let wine = plan.server.as_ref().zip(plan.prefix.as_ref());
                setup(os, data, step, wine, state)?
            }
        }
    }
    Ok(())
}

/// Make the prefix, let its runner complete it with the `complete` programs, and record it: the
/// one way a prefix gets its epoch in the status file (RUY-2351). It may be cut at any moment, by a
/// kill or by the power. Before the first change to the prefix the status file says that it is
/// being made, and what is in it then is nobody's save; the record that it is complete is written
/// only once it is, with the runner's server gone (it writes the registry as it ends) and
/// everything flushed to disk. Nothing of the package starts before that record.
fn make_prefix(
    os: &mut dyn LaunchOs,
    data: &str,
    p: &PrefixPlan,
    work: &PrefixWork,
    (complete, server): (&[Command], &Server),
    state: &mut State,
) -> Result<(), Failure> {
    let saves = match &work.rebuild {
        Some(r) => back_up(os, data, p, r, state)?,
        None => Vec::new(),
    };
    state.prefix.begun(&p.rel);
    save(os, data, state)?;
    os.remove(data, &p.rel).map_err(|e| {
        io_failure(
            "launch.prefix",
            "The game's old prefix cannot be removed",
            &e,
        )
    })?;
    create_prefix(os, data, p)?;
    if let Some(r) = &work.rebuild {
        restore(os, data, p, r.from, &saves)?;
    }
    let took = step_end(
        os.run_to_server_end(complete, server, SETUP_TIMEOUT),
        SETUP_TIMEOUT,
    )
    .map_err(|why| {
        Failure::new(
            launch_codes::SETUP_FAILED,
            format!("The game's prefix is not complete: the first program in it {why}."),
        )
    })?;
    os.log(&format!(
        "the prefix is complete; the first program in it took {:.1} s",
        took.as_secs_f64()
    ));
    os.sync(data)
        .map_err(|e| io_failure("launch.prefix", "The game's prefix cannot be kept", &e))?;
    state.prefix.done(work.epoch);
    save(os, data, state)?;
    if let Some(r) = &work.rebuild {
        prune_sets(os, data, &backups(&p.rel), Some(r.from));
        // One that still counted got the name of its prefix (`turn_to_runner`).
        prune_sets(os, data, &UNNAMED_BACKUPS, None);
    }
    Ok(())
}

/// A new prefix: the template copied (links as links), then `dosdevices` with `c:` and `z:`,
/// which a template never holds (05 §6.3). Without a template the runner creates the prefix.
fn create_prefix(os: &mut dyn LaunchOs, data: &str, p: &PrefixPlan) -> Result<(), Failure> {
    let Some(template) = &p.template else {
        return Ok(());
    };
    let fail =
        |e: std::io::Error| io_failure("launch.prefix", "The game's prefix cannot be created", &e);
    os.copy(template, "", data, &p.rel).map_err(fail)?;
    os.make_dirs(data, &join(&p.rel, "dosdevices"))
        .map_err(fail)?;
    os.symlink("../drive_c", data, &join(&p.rel, "dosdevices/c:"))
        .map_err(fail)?;
    os.symlink("/", data, &join(&p.rel, "dosdevices/z:"))
        .map_err(fail)?;
    Ok(())
}

fn rebuild_failure(e: &std::io::Error) -> Failure {
    io_failure(
        "launch.epoch",
        "The game's prefix cannot be rebuilt for its update",
        e,
    )
}

/// The saves of the prefix that is made again (ADR-037), in its backup of epoch `from`: the paths
/// that are there. It is the only one kept of this prefix: older ones go once the new one is recorded
/// ([`prune_sets`]). `state` says "the backup counts" only once the copy is flushed to disk
/// (05 §6.3); the caller writes that. One that counts already is not made again.
///
/// A save behind a planted link is not followed and not kept (what the link points at is not in the
/// prefix, and removing the prefix removes only the link).
fn back_up(
    os: &mut dyn LaunchOs,
    data: &str,
    p: &PrefixPlan,
    Rebuild { from, saves }: &Rebuild,
    state: &mut State,
) -> Result<Vec<String>, Failure> {
    if state.prefix.backup_of == Some(*from) {
        return Ok(saves.clone());
    }
    let fail = |e: std::io::Error| rebuild_failure(&e);
    let backup = backups(&p.rel).path(*from);
    let mut kept = Vec::new();
    os.remove(data, &backup).map_err(fail)?;
    os.make_dirs(data, &backup).map_err(fail)?;
    for s in saves {
        match os.copy(data, &join(&p.rel, s), data, &join(&backup, s)) {
            Ok(true) => kept.push(s.clone()),
            Ok(false) => {}
            Err(e) if NotFollowed::is(&e) => os.log(&format!("save {s} skipped: {e}")),
            Err(e) => return Err(fail(e)),
        }
    }
    os.sync(data).map_err(fail)?;
    state.prefix.backup_of = Some(*from);
    Ok(kept)
}

/// The `saves` of the backup of epoch `from` back into the new prefix, over what the template has there.
fn restore(
    os: &mut dyn LaunchOs,
    data: &str,
    p: &PrefixPlan,
    from: u64,
    saves: &[String],
) -> Result<(), Failure> {
    let backup = backups(&p.rel).path(from);
    for s in saves {
        match os.copy(data, &join(&backup, s), data, &join(&p.rel, s)) {
            Ok(_) => {}
            Err(e) if NotFollowed::is(&e) => os.log(&format!("save {s} not restored: {e}")),
            Err(e) => return Err(rebuild_failure(&e)),
        }
    }
    Ok(())
}

/// Remove every set of `sets` but number `kept`, if any (the newest, just made: an epoch backup, 05 §6.3,
/// or what a game-tree update kept aside, ADR-040), each without following a link. Housekeeping: a
/// failure is a log line and the launch goes on.
pub(crate) fn prune_sets(os: &mut dyn LaunchOs, data: &str, sets: &Sets, kept: Option<u64>) {
    let Ok(names) = os.list(data, sets.dir) else {
        return;
    };
    for (name, _) in names {
        if sets.number(&name).is_some_and(|n| Some(n) != kept) {
            if let Err(e) = os.remove(data, &join(sets.dir, &name)) {
                os.log(&format!("old set {}/{name} not removed: {e}", sets.dir));
            }
        }
    }
}

fn exit_text(exit: Exit, limit: Duration) -> String {
    match exit {
        Exit::Code(c) => format!("ended with code {c}"),
        Exit::Signal(s) => format!("was stopped by signal {s}"),
        Exit::TimedOut => format!("did not finish within {} minutes", limit.as_secs() / 60),
    }
}

/// How long the programs of a step took when all ended with 0 within `limit`, else how the one that
/// did not ended.
fn step_end(ended: std::io::Result<(Exit, Duration)>, limit: Duration) -> Result<Duration, String> {
    match ended {
        Ok((Exit::Code(0), took)) => Ok(took),
        Ok((exit, _)) => Err(exit_text(exit, limit)),
        Err(e) => Err(format!("could not be started ({e})")),
    }
}

/// Flush the registry of the prefix `p` after a setup step, so that no write of the status file
/// comes to the disk before it. A file of the registry that is a link is the player's or the game's
/// own arrangement: Wine writes through it, and it is left to them.
fn flush_step(os: &mut dyn LaunchOs, data: &str, p: &PrefixPlan) -> Result<(), Failure> {
    match os.sync_files(data, &p.rel, &REGISTRY) {
        Ok(_) => Ok(()),
        Err(e) if NotFollowed::is(&e) => {
            os.log(&format!("a file of the registry is not flushed: {e}"));
            Ok(())
        }
        Err(e) => Err(io_failure(
            "launch.prefix",
            "What the game's setup wrote to the registry cannot be kept",
            &e,
        )),
    }
}

/// Run one setup step (the step and what runs after it together within [`SETUP_TIMEOUT`]). In a
/// prefix (`wine`) its server is waited for within the same time, and the registry it wrote is on
/// disk before anything is written to the status file. A failure is written there and stops the
/// launch.
fn setup(
    os: &mut dyn LaunchOs,
    data: &str,
    step: &SetupRun,
    wine: Option<(&Server, &PrefixPlan)>,
    state: &mut State,
) -> Result<(), Failure> {
    os.log(&format!("setup step {}", step.id));
    let cmds: Vec<Command> = std::iter::once(&step.command)
        .chain(&step.then)
        .cloned()
        .collect();
    let ended = match wine {
        Some((server, _)) => os.run_to_server_end(&cmds, server, SETUP_TIMEOUT),
        None => os.run(&cmds, SETUP_TIMEOUT),
    };
    let flushed = wine.map_or(Ok(()), |(_, p)| flush_step(os, data, p));
    match step_end(ended, SETUP_TIMEOUT) {
        Ok(_) => {
            flushed?;
            if step.once {
                state.prefix.setup_done.push(step.id.clone());
            }
            state.setup_failed = None;
            save(os, data, state)
        }
        Err(why) => {
            if let Err(e) = flushed {
                os.log(&e.message);
            }
            let failure = Failure::new(
                launch_codes::SETUP_FAILED,
                format!("The game's first-time setup step {} {why}.", step.id),
            );
            state.setup_failed = Some(SetupFailure {
                step: step.id.clone(),
                message: failure.message.clone(),
            });
            save(os, data, state)?;
            Err(failure)
        }
    }
}
