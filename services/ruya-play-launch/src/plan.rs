//! The pure core (ADR-037): from the checked manifest, the runners and what the status file says,
//! the command that starts the game and the steps before it. Nothing here touches the disk.
//!
//! * **Argv** (`S()` is a command after placeholder substitution): native, emulator and engine
//!   `S(run.command)`; wine `[root/entry.wine] + S(...)`; proton
//!   `[root/entry.proton, "waitforexitandrun"] + S(...)`. Setup steps run through the same
//!   wrapper: wine `[wine] + S(step)` then `wineserver -w`, proton `[proton, "run"] + S(step)`.
//! * **Environment:** the base environment, then `run.env` (already held to the deny table of
//!   05 §6.3 by `parse_manifest`), then the launcher's own variables: wine `WINEPREFIX`,
//!   `WINESERVER`, `WINELOADER` and, only when this launch creates the prefix, `WINEARCH`; proton
//!   `STEAM_COMPAT_DATA_PATH` and `STEAM_COMPAT_CLIENT_INSTALL_PATH`, plus `SteamAppId=0` and
//!   `SteamGameId=0` (no Steam game id outside Steam; protonfixes needs one) and
//!   [`PROTON_NO_HIDRAW`], which nothing in `run.env` undoes; every kind gets
//!   `PWD`, the working folder of the command. The game itself (no setup step) also gets
//!   `WINEDEBUG` ([`WINE_ERRORS`]) unless `WINEDEBUG` or `PROTON_LOG` is set already.
//!   Every program of plain Wine also gets `WINEDLLOVERRIDES` with [`WINE_NO_INSTALLERS`], joined
//!   with the package's own ([`dll_overrides`]).
//! * **Prefix** (wine, proton): `runner::prefix_dir`. A missing prefix is created from
//!   `run.prefix.template` (copied, then `dosdevices`), else by the runner; a prefix made for a
//!   lower `run.prefix.epoch` is rebuilt with the `prefix:` saves kept. In each prefix made so a first
//!   program runs before any setup step: [`WINE_NO_HIDRAW`] or [`PROTON_FIRST`].
//! * **Setup:** a `once` step runs when this prefix has not done it; a step without `once` runs at
//!   every launch.
//! * **Game tree** (`run.writable`, ADR-040): `${game}` is `${data}/.ruya-play/game`, which
//!   [`crate::game`] makes before the setup steps run.
//! * **The player's ROM** (`requires.rom`, ADR-039 amendment 2): `${rom}` is the path of the ROM
//!   the launcher got through the door ([`crate::rom`]). [`rom_needed`] says whether this launch
//!   needs it: `${rom}` in `run.command`, or in a setup step that runs this time.

use crate::game;
use crate::os::{join, Command};
use crate::runners::FoundRunner;
use crate::state::{PrefixRecord, RunnerInUse, State};
use crate::windows::Server;
use crate::Failure;
use ruya_play_format::manifest::{placeholders, Component, Manifest, SetupStep};
use ruya_play_format::resolve::{self, Chosen, Note, Override};
use ruya_play_format::runner::{self, BundledRunner, Entry};
use std::collections::BTreeMap;

/// Where the package is in the sandbox.
pub const APP: &str = "/app";
/// `${payload}`.
pub const PAYLOAD: &str = "/app/payload";

/// `WINEDEBUG` for a game whose package sets none: every channel's errors, nothing else.
pub const WINE_ERRORS: &str = "-all,err+all";

/// What makes Proton read every pad through its event node (matched pads, 06 §5.5): no hidraw node
/// opens in a sandbox, and winebus ignores a Sony pad it means to read there. The one home of the
/// name: ruya-session sets it for every launch (`console_env`), [`plan`] again after `run.env`.
pub const PROTON_NO_HIDRAW: (&str, &str) = ("PROTON_DISABLE_HIDRAW", "1");

/// GE-Proton takes [`PROTON_NO_HIDRAW`] out again when one of these is 1 (its `proton` script), so
/// none reaches it. What they ask for needs hidraw, which no game has.
const PROTON_HIDRAW_AGAIN: [&str; 2] = [
    "PROTON_STEAMINPUT_FALLBACK",
    "PROTON_STEAMINPUT_XINPUT_FALLBACK",
];

/// The same for plain Wine, which has no such variable: the program and arguments that set the value
/// winebus reads when it starts. In the prefix for good, so it is the first program of a prefix
/// made anew ([`Action::Prefix`]), and of no other.
const WINE_NO_HIDRAW: [&str; 10] = [
    "reg",
    "add",
    r"HKLM\System\CurrentControlSet\Services\WineBus",
    "/v",
    "DisableHidraw",
    "/t",
    "REG_DWORD",
    "/d",
    "1",
    "/f",
];

/// The image's plain Wine ships no Mono and no Gecko, and asks to install them in a window that
/// waits for a click nobody with a controller can give (RUY-2417): `mscoree.dll` asks when it is
/// registered, while a prefix is made or updated, `mshtml.dll` when a program first uses it. With
/// the two DLLs off nothing asks, and a program that needs one fails to load it instead. A package
/// that brings its own, a bundled Wine too, sets `mscoree=b` or `mshtml=b` in `run.env`.
const WINE_NO_INSTALLERS: &str = "mscoree,mshtml=";

/// The variable Wine reads DLL overrides from.
const WINE_OVERRIDES: &str = "WINEDLLOVERRIDES";

/// `WINEDLLOVERRIDES` of `weaker` and then `stronger`: for a DLL both name, Wine takes the later.
fn dll_overrides(weaker: &str, stronger: &str) -> String {
    match (weaker, stronger) {
        ("", only) | (only, "") => only.to_string(),
        _ => format!("{weaker};{stronger}"),
    }
}

/// The first program of a new Proton prefix ([`Action::Prefix`]): one that ends at once.
const PROTON_FIRST: [&str; 3] = [r"c:\windows\system32\cmd.exe", "/c", "exit"];

/// Everything [`plan`] decides from.
pub struct Inputs<'a> {
    /// The re-checked `/app/play.json`.
    pub manifest: &'a Manifest,
    /// The runner of each bundled copy, by component id (`runner::bundled_runners`).
    pub bundled: &'a BTreeMap<String, BundledRunner>,
    /// The OS's runners found in the sandbox.
    pub system: &'a [FoundRunner],
    /// The player's choice (`--runner=`).
    pub over: Override,
    /// The environment the launcher was started with.
    pub base_env: &'a BTreeMap<String, String>,
    /// The status file, turned to the folder of this package's runner ([`State::turn_to`]).
    pub state: &'a State,
    /// Whether something is at the prefix path now.
    pub prefix_exists: bool,
    /// `${rom}`: the path of the player's ROM, once the launcher has it ([`rom_needed`]).
    pub rom: Option<&'a str>,
}

/// One step before the game starts, in order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    /// Create these folders below `${data}`.
    MakeDirs(Vec<String>),
    /// Make the prefix, complete it, and record it.
    Prefix {
        /// How it is made.
        work: PrefixWork,
        /// The first program that runs in it, and for wine `wineserver -w` after it: while they run
        /// the runner fills the prefix (or brings the template's up to date). Only when they ended
        /// with 0 and the server ([`Plan::server`]) is gone is the prefix complete; nothing of the
        /// package starts in one that is not.
        complete: Vec<Command>,
    },
    /// Run a setup step.
    Setup(SetupRun),
}

/// How a prefix is made, for the epoch it is recorded with once it is complete.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PrefixWork {
    /// The package's `run.prefix.epoch`.
    pub epoch: u64,
    /// None: there is no prefix, or only what the launcher left of one it was making: that goes, and
    /// a new one is created (from the template when the package has one).
    pub rebuild: Option<Rebuild>,
}

/// A prefix made again: the `saves` copied to its backup of epoch `from`
/// ([`crate::state::backups`]), the prefix removed and created, the saves copied back. When the
/// status file already has that backup (`PrefixRecord::backup_of`), the prefix, whole, half made or gone, is worth nothing and the work starts
/// at its removal.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Rebuild {
    /// The epoch of the prefix the saves are from; 0 for one that is not recorded.
    pub from: u64,
    /// The `prefix:` saves, as paths below the prefix.
    pub saves: Vec<String>,
}

/// A setup step ready to run.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SetupRun {
    /// The step's id.
    pub id: String,
    /// Record it in the status file when it passes.
    pub once: bool,
    /// The step itself.
    pub command: Command,
    /// What runs after it, under the same timeout (wine: `wineserver -w`).
    pub then: Option<Command>,
}

/// The prefix of a wine or proton runner.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PrefixPlan {
    /// The prefix below `${data}` (`prefix`, `proton/pfx`).
    pub rel: String,
    /// The template's folder in `/app`, when the package ships one.
    pub template: Option<String>,
}

/// What [`plan`] decided.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plan {
    /// The game.
    pub command: Command,
    /// What happens before it, in order.
    pub actions: Vec<Action>,
    /// `${data}`.
    pub data: String,
    /// The prefix, for wine and proton.
    pub prefix: Option<PrefixPlan>,
    /// How the Wine server is known, for wine and proton.
    pub server: Option<Server>,
    /// The runner of `run.component` (none for native).
    pub runner: Option<RunnerInUse>,
    /// Facts worth a log line (the override did not apply, a fence).
    pub notes: Vec<String>,
}

/// A chosen runner on disk.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Root {
    /// Its folder.
    pub path: String,
    /// Its programs.
    pub entry: Entry,
    /// What the status file records.
    pub in_use: RunnerInUse,
    /// The version the developer tested the component with, for "Tested with 9.20".
    pub tested: Option<String>,
    /// The player's choice could not be honoured (no bundled copy, no usable OS runner of the
    /// bundled copy's family), so this is the package default's runner (the resolver's
    /// `Override*Unavailable` note; Library1 `play_fallback`, RUY-905).
    pub fallback: bool,
}

/// The values of the placeholders of 05 §6.3.
pub struct Places {
    /// `${payload}`.
    pub payload: String,
    /// `${data}`.
    pub data: String,
    /// `${config}`.
    pub config: String,
    /// `${prefix}`, for wine and proton.
    pub prefix: Option<String>,
    /// `${disc}`: the first disc.
    pub disc: Option<String>,
    /// `${game}`: the game tree, for a package with `run.writable`.
    pub game: Option<String>,
    /// `${rom}`: the player's ROM, for a launch that got it through the door.
    pub rom: Option<String>,
    /// `${component:<id>}`: each component's root.
    pub components: BTreeMap<String, String>,
}

/// The value of the placeholder `name` of `limits::PLACEHOLDERS`: `None` when `name` is none of
/// them (it stays as written), `Some(None)` when it is one without a value for this game. One arm
/// per name; a test holds the arms to the format's list.
fn place<'a>(name: &str, places: &'a Places) -> Option<Option<&'a str>> {
    Some(match name {
        "payload" => Some(places.payload.as_str()),
        "data" => Some(places.data.as_str()),
        "config" => Some(places.config.as_str()),
        "prefix" => places.prefix.as_deref(),
        "disc" => places.disc.as_deref(),
        "game" => places.game.as_deref(),
        "rom" => places.rom.as_deref(),
        _ => return None,
    })
}

/// Replace the placeholders of `s` (05 §6.3): `${payload}`, `${data}`, `${config}`, `${prefix}`,
/// `${disc}`, `${game}`, `${rom}` and `${component:<id>}`, read with the format's one reading of
/// the grammar (`manifest::placeholders`). Anything else, `${HOME}` or a `$` without braces, stays
/// as written. A named placeholder with no value here (`${prefix}` for a native game) is a
/// failure.
pub fn substitute(s: &str, places: &Places) -> Result<String, Failure> {
    let mut out = String::with_capacity(s.len());
    let mut copied = 0;
    for p in placeholders(s) {
        out.push_str(&s[copied..p.start]);
        copied = p.end;
        let name = p.name;
        let value = if let Some(id) = name.strip_prefix("component:") {
            Some(places.components.get(id).cloned().ok_or_else(|| {
                Failure::new(
                    "launch.placeholder",
                    format!("The game names the component {id}, which has no runner here."),
                )
            })?)
        } else if let Some(v) = place(name, places) {
            Some(
                v.ok_or_else(|| {
                    Failure::new(
                        "launch.placeholder",
                        format!("The game uses ${{{name}}}, which has no value for its runner."),
                    )
                })?
                .to_string(),
            )
        } else {
            None
        };
        match value {
            Some(v) => out.push_str(&v),
            None => out.push_str(&s[p.start..p.end]),
        }
    }
    out.push_str(&s[copied..]);
    Ok(out)
}

/// Whether `args` name `${rom}`.
fn names_rom(args: &[String]) -> bool {
    args.iter()
        .any(|a| placeholders(a).any(|p| p.name == "rom"))
}

/// The prefix work this launch does before anything runs: end a rebuild that was cut short, create
/// a missing prefix, or make one again that is not recorded as complete or was made for a lower
/// `run.prefix.epoch`, with its `prefix:` saves kept. None for a kind without a prefix and for a
/// prefix that is recorded and up to date.
///
/// The status file decides before the folder does (RUY-2350): while it has a backup, the saves are
/// there and not in the prefix, so a missing prefix is a rebuild to end, not a new game. A prefix
/// the launcher was making when it was cut or failed is made anew: nothing in it is a save, and one
/// of its files may be cut off (RUY-2351). A folder without either record is one whose status file
/// was lost, and saves may be in it.
fn prefix_work(m: &Manifest, record: &PrefixRecord, prefix_exists: bool) -> Option<PrefixWork> {
    let rel = runner::prefix_rel(&m.run.runner)?;
    let epoch = m.run.prefix.as_ref().map_or(0, |p| p.epoch);
    let from = match (record.backup_of, record.epoch) {
        (Some(from), _) => from,
        (None, _) if !prefix_exists || record.making.as_deref() == Some(rel) => {
            return Some(PrefixWork {
                epoch,
                rebuild: None,
            })
        }
        (None, Some(made)) if made >= epoch => return None,
        (None, made) => made.unwrap_or(0),
    };
    let saves = m
        .data
        .saves
        .iter()
        .filter_map(|s| s.strip_prefix("prefix:"))
        .map(|s| s.trim_end_matches('/').to_string())
        .collect();
    Some(PrefixWork {
        epoch,
        rebuild: Some(Rebuild { from, saves }),
    })
}

/// The setup steps that run at this launch, in order: every step without `once`, and a `once`
/// step this prefix has not done (all of them when `fresh`: the prefix is new or rebuilt).
fn steps_to_run<'a>(
    m: &'a Manifest,
    state: &'a State,
    fresh: bool,
) -> impl Iterator<Item = &'a SetupStep> {
    m.run.setup.iter().filter(move |step| {
        let done = !fresh && state.prefix.setup_done.iter().any(|d| d == &step.id);
        !(step.once && done)
    })
}

/// Whether this launch needs the player's ROM (`${rom}`, [`crate::rom`]): `run.command` names it,
/// or a setup step that runs this time does. A `once` step already done asks for nothing, so a
/// package that needs the ROM only to unpack it once asks the door once.
/// `state` is the status file and `prefix_exists` whether something is at the prefix path now, as
/// [`Inputs`] has them.
pub fn rom_needed(m: &Manifest, state: &State, prefix_exists: bool) -> bool {
    let fresh = prefix_work(m, &state.prefix, prefix_exists).is_some();
    names_rom(&m.run.command) || steps_to_run(m, state, fresh).any(|step| names_rom(&step.command))
}

fn substitute_all(args: &[String], places: &Places) -> Result<Vec<String>, Failure> {
    args.iter().map(|a| substitute(a, places)).collect()
}

/// An absolute folder from the environment (`XDG_DATA_HOME`, `XDG_CONFIG_HOME`).
pub fn env_dir(env: &BTreeMap<String, String>, name: &str) -> Result<String, Failure> {
    match env.get(name) {
        Some(v)
            if v.starts_with('/')
                && !v.split('/').any(|c| c == "..")
                && !v.chars().any(char::is_control) =>
        {
            Ok(v.trim_end_matches('/').to_string())
        }
        _ => Err(Failure::new(
            "launch.environment",
            format!("{name} is not set to a folder, so the game has nowhere to keep its data."),
        )),
    }
}

fn root_of(
    c: &Component,
    chosen: &Chosen,
    bundled: &BTreeMap<String, BundledRunner>,
    system: &[FoundRunner],
) -> Result<Root, Failure> {
    match chosen {
        Chosen::Bundled { version } => {
            let (Some(b), Some(r)) = (&c.bundled, bundled.get(&c.id)) else {
                return Err(Failure::new(
                    "resolve.no_bundled",
                    format!("The component {} has no bundled copy.", c.id),
                ));
            };
            Ok(Root {
                path: join(APP, b.path.trim_end_matches('/')),
                entry: r.entry.clone(),
                in_use: RunnerInUse {
                    component: c.id.clone(),
                    family: r.family.clone(),
                    version: version.clone(),
                    source: "bundled".into(),
                    hash: None,
                },
                tested: None,
                fallback: false,
            })
        }
        Chosen::System { family, version } => {
            let found = system
                .iter()
                .find(|f| &f.runner.family == family && &f.runner.version == version)
                .ok_or_else(|| {
                    Failure::new(
                        "launch.runner_missing",
                        format!("The OS runner {family} {version} is not in the sandbox."),
                    )
                })?;
            if found.runner.kind != c.kind {
                return Err(Failure::new(
                    "launch.runner_kind",
                    format!(
                        "The OS runner {family} {version} is a {} runner, but the game needs a {} runner.",
                        found.runner.kind, c.kind
                    ),
                ));
            }
            Ok(Root {
                path: found.root.clone(),
                entry: found.runner.entry.clone(),
                in_use: RunnerInUse {
                    component: c.id.clone(),
                    family: family.clone(),
                    version: version.clone(),
                    source: "system".into(),
                    hash: found.hash.clone(),
                },
                tested: None,
                fallback: false,
            })
        }
    }
}

fn note_text(id: &str, n: &Note) -> String {
    match n {
        Note::OverrideBundledUnavailable => {
            format!("{id}: there is no bundled copy, so the package default runs")
        }
        Note::OverrideSystemUnavailable => {
            format!("{id}: the OS runner cannot serve it, so the package default runs")
        }
        Note::FencedByMaxMajor { have } => {
            format!("{id}: the OS runner {have} is above max_major, so the bundled copy runs")
        }
    }
}

/// The runner of every component, by id, and the notes on how they were decided: the one place
/// that calls `resolve::resolve` and finds the chosen runner on disk. [`plan`] and the library's
/// dry run ([`crate::dry_run`]) both start here.
pub fn pick_runners(
    manifest: &Manifest,
    bundled: &BTreeMap<String, BundledRunner>,
    system: &[FoundRunner],
    over: Override,
) -> Result<(BTreeMap<String, Root>, Vec<String>), Failure> {
    let families = runner::bundled_families(bundled);
    let found: Vec<_> = system.iter().map(FoundRunner::system_runner).collect();
    let resolution = resolve::resolve(&manifest.components, &found, &families, over);
    let mut notes = Vec::new();
    let mut roots: BTreeMap<String, Root> = BTreeMap::new();
    for (c, r) in manifest.components.iter().zip(&resolution.components) {
        notes.extend(r.notes.iter().map(|n| note_text(&c.id, n)));
        let chosen = r
            .outcome
            .as_ref()
            .map_err(|why| Failure::new(why.code(), why.message()))?;
        let mut root = root_of(c, chosen, bundled, system)?;
        root.tested = r.tested.clone();
        root.fallback = r.notes.iter().any(|n| {
            matches!(
                n,
                Note::OverrideBundledUnavailable | Note::OverrideSystemUnavailable
            )
        });
        roots.insert(c.id.clone(), root);
    }
    Ok((roots, notes))
}

/// Decide how the game starts (see the module docs).
pub fn plan(inp: &Inputs<'_>) -> Result<Plan, Failure> {
    let m = inp.manifest;
    let run = &m.run;
    let data = env_dir(inp.base_env, "XDG_DATA_HOME")?;
    let config = env_dir(inp.base_env, "XDG_CONFIG_HOME")?;

    // Every component gets its runner from the one resolver.
    let (roots, notes) = pick_runners(m, inp.bundled, inp.system, inp.over)?;
    let main = run.component.as_ref().and_then(|id| roots.get(id));

    // The prefix, for the kinds that have one.
    let prefix_path = runner::prefix_dir(&run.runner, &data);
    let prefix = runner::prefix_rel(&run.runner).map(|rel| PrefixPlan {
        rel: rel.to_string(),
        template: run
            .prefix
            .as_ref()
            .and_then(|p| p.template.as_ref())
            .map(|t| join(APP, t.trim_end_matches('/'))),
    });
    let places = Places {
        payload: PAYLOAD.into(),
        data: data.clone(),
        config,
        prefix: prefix_path,
        disc: run.discs.first().map(|d| join(APP, d)),
        game: (!run.writable.is_empty()).then(|| join(&data, game::TREE)),
        rom: inp.rom.map(str::to_string),
        components: roots
            .iter()
            .map(|(id, r)| (id.clone(), r.path.clone()))
            .collect(),
    };

    let mut actions = Vec::new();
    if prefix.is_some() && run.runner == "proton" {
        let rel = runner::PROTON_REL;
        actions.push(Action::MakeDirs(
            [rel.compat_data, rel.client].map(str::to_string).to_vec(),
        ));
    }
    let work = prefix_work(m, &inp.state.prefix, inp.prefix_exists);
    let fresh = work.is_some();

    // The environment: base, then run.env, then the launcher's own.
    let mut env = inp.base_env.clone();
    env.extend(run.env.iter().map(|(k, v)| (k.clone(), v.clone())));
    let mut wrapper: Vec<String> = Vec::new();
    let mut setup_wrapper: Vec<String> = Vec::new();
    let mut then: Option<Vec<String>> = None;
    let mut server = None;
    // Set for the launcher's own programs, over the package's: no package entry brings a question
    // back where the prefix is made.
    let mut own_overrides = None;
    match (run.runner.as_str(), main.map(|r| (&r.path, &r.entry))) {
        ("wine", Some((root, Entry::Wine { wine, wineserver }))) => {
            let (wine, wineserver) = (join(root, wine), join(root, wineserver));
            env.insert(
                "WINEPREFIX".into(),
                places.prefix.clone().unwrap_or_default(),
            );
            env.insert("WINESERVER".into(), wineserver.clone());
            env.insert("WINELOADER".into(), wine.clone());
            env.remove("WINEARCH");
            // A setup step and the game: the same, but the package's entries win.
            let package = env.get(WINE_OVERRIDES).cloned().unwrap_or_default();
            own_overrides = Some(dll_overrides(&package, WINE_NO_INSTALLERS));
            env.insert(
                WINE_OVERRIDES.into(),
                dll_overrides(WINE_NO_INSTALLERS, &package),
            );
            if let Some(arch) = run.prefix.as_ref().and_then(|p| p.arch.as_ref()) {
                if fresh {
                    env.insert("WINEARCH".into(), arch.clone());
                }
            }
            server = Some(Server::new(Some(&wineserver)));
            wrapper = vec![wine.clone()];
            setup_wrapper = vec![wine];
            then = Some(vec![wineserver, "-w".into()]);
        }
        ("proton", Some((root, Entry::Proton { proton }))) => {
            let proton = join(root, proton);
            let dirs = runner::proton_dirs(&data);
            env.insert("STEAM_COMPAT_DATA_PATH".into(), dirs.compat_data);
            env.insert("STEAM_COMPAT_CLIENT_INSTALL_PATH".into(), dirs.client);
            // Outside Steam there is no game id. GE-Proton's protonfixes parses one out of
            // STEAM_COMPAT_DATA_PATH when none of these is set, and fails on a path without digits;
            // `0` makes it apply its defaults only. umu's own `UMU_ID` is refused in `run.env`, and
            // protonfixes reads it before SteamAppId, so one inherited from the launcher's own
            // environment would beat the 0: it is not passed on.
            env.insert("SteamAppId".into(), "0".into());
            env.insert("SteamGameId".into(), "0".into());
            env.remove("UMU_ID");
            // WINEPREFIX is the platform's (05 §6.3): Proton derives its own from
            // STEAM_COMPAT_DATA_PATH, so an inherited one is not passed on.
            env.remove("WINEPREFIX");
            let (name, value) = PROTON_NO_HIDRAW;
            env.insert(name.into(), value.into());
            for name in PROTON_HIDRAW_AGAIN {
                env.remove(name);
            }
            server = Some(Server::new(None));
            wrapper = vec![proton.clone(), "waitforexitandrun".into()];
            setup_wrapper = vec![proton, "run".into()];
        }
        ("wine" | "proton", _) => {
            return Err(Failure::new(
                "launch.runner_entry",
                format!("The {} runner has no program to start.", run.runner),
            ))
        }
        _ => {}
    }

    let cwd = substitute(run.cwd.as_deref().unwrap_or("${payload}"), &places)?;
    // The shell that would set PWD is not here (the launcher starts the game directly), and
    // protonfixes reads it unguarded: it is the working folder every command below gets.
    env.insert("PWD".into(), cwd.clone());
    let command_of = |head: &[String], args: &[String]| -> Result<Command, Failure> {
        let mut argv = head.to_vec();
        argv.extend(substitute_all(args, &places)?);
        Ok(Command {
            argv,
            env: env.clone(),
            cwd: cwd.clone(),
        })
    };
    if let Some(work) = work {
        let first: &[&str] = match run.runner.as_str() {
            "wine" => &WINE_NO_HIDRAW,
            _ => &PROTON_FIRST,
        };
        let first: Vec<String> = first.iter().map(|a| a.to_string()).collect();
        let mut complete = vec![command_of(&setup_wrapper, &first)?];
        if let Some(wait) = &then {
            complete.push(command_of(wait, &[])?);
        }
        if let Some(overrides) = &own_overrides {
            for program in &mut complete {
                program.env.insert(WINE_OVERRIDES.into(), overrides.clone());
            }
        }
        actions.push(Action::Prefix { work, complete });
    }
    for step in steps_to_run(m, inp.state, fresh) {
        let then = match &then {
            Some(t) => Some(command_of(t, &[])?),
            None => None,
        };
        actions.push(Action::Setup(SetupRun {
            id: step.id.clone(),
            once: step.once,
            command: command_of(&setup_wrapper, &step.command)?,
            then,
        }));
    }
    let mut command = command_of(&wrapper, &run.command)?;
    if prefix.is_some()
        && !["WINEDEBUG", "PROTON_LOG"]
            .iter()
            .any(|k| env.contains_key(*k))
    {
        // Wine's `err:` lines and no others (it adds `fixme:` by itself, Proton turns all off): the
        // reason of a game that dies while it loads (`tail`). With PROTON_LOG Proton chooses its own.
        command.env.insert("WINEDEBUG".into(), WINE_ERRORS.into());
    }
    Ok(Plan {
        command,
        actions,
        data,
        prefix,
        server,
        runner: main.map(|r| r.in_use.clone()),
        notes,
    })
}
