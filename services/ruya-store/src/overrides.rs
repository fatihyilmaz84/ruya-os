//! An installed app's Flatpak permissions and the console's override on top of them (RUY-744,
//! 03 §4.4). Flatpak keeps both in the same keyfile form: the app's `metadata` and the override in
//! `/var/lib/flatpak/overrides/<id>` (`flatpak override --show`). This module reads that form into
//! a [`Context`], merges an override onto an app the way Flatpak does, names the permission keys
//! of the contract (`network`, `home-files`, ...; `appstream::permissions` is this module's
//! reading of a metadata file), tells the console's own withdrawals (the sandbox [`floor`]) from an
//! admin's (RUY-1504) and decides what the console may withdraw, as fixed argument lists for
//! `flatpak override --system`. An override built from these lists only withdraws: it never
//! grants what the app does not ask for. [`render`] is the one writer of a whole override: the
//! sandbox floor (`ruya_flatpak::escape`, ADR-048 A15 amendment (b)) and the withdrawals, in
//! one keyfile. Pure; the command and the file write run in `flatpak_cli.rs`.

use std::collections::{BTreeMap, BTreeSet};

use ruya_flatpak::escape;
use ruya_keyfile::{list_items, Keyfile, KeyfileError, MAX_BYTES};

/// The caps of an override file, in bytes. The app's author chooses the metadata, which has the
/// keyfile reader's cap ([`MAX_BYTES`]); the override is the console's own file, and what it takes
/// away must never be out of reach for being long. So there are two: the most an install, update or
/// rollback may leave behind ([`render_for_deploy`]), and the most every reader and writer takes.
/// Between them there is room for one more whole floor, whatever a later version of the console
/// takes away and whatever an admin withdraws.
pub const DEPLOY_MAX: usize = 256 * 1024;
pub const OVERRIDE_MAX: usize = 512 * 1024;

/// How many times as long as its metadata an app's floor is at most, with every other permission
/// withdrawn too: an entry `~/x/y;` becomes `!~/x/y;` and the private folder `x;`, less than twice
/// its length; the rest is room for the group headers and the fixed names.
const FLOOR_GROWTH: usize = 3;

// Any app that can be read can be installed, and an override at the first cap takes a whole floor.
const _: () = assert!(FLOOR_GROWTH * MAX_BYTES <= DEPLOY_MAX);
const _: () = assert!(DEPLOY_MAX + FLOOR_GROWTH * MAX_BYTES <= OVERRIDE_MAX);

/// The permission keys of the contract (Store1.xml, App record `permissions`), in its
/// plain-language order.
pub const KEYS: [&str; 7] = [
    "network",
    "home-files",
    "host-files",
    "all-devices",
    "audio",
    "gamepad",
    "session-bus",
];

/// The keys of [`KEYS`] an admin has to approve for a Standard profile (03 §4.4). The shell's list is
/// `PermissionText.qml`'s, the contract's is in Store1.xml: `tests/contract.rs` holds them together.
pub const HIGH_RISK: [&str; 3] = ["all-devices", "host-files", "session-bus"];

/// The `[Context]` and `[Session Bus Policy]` groups of a metadata or override keyfile. Each list
/// entry is granted (`x`) or negated (`!x`); a later entry of the same name wins, as in Flatpak.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct Context {
    shared: BTreeMap<String, bool>,
    sockets: BTreeMap<String, bool>,
    devices: BTreeMap<String, bool>,
    /// Filesystem entries by path, the `:ro`/`:rw`/`:create` mode cut off.
    filesystems: BTreeMap<String, bool>,
    /// The app's private folders (`persistent`), as the file spells them. They grant nothing.
    persistent: BTreeSet<String>,
    /// `[Session Bus Policy]`: bus name -> `talk` | `own` | `see` | `none`.
    session_bus: BTreeMap<String, String>,
}

impl Context {
    /// Reads an app's metadata as Flatpak does (`ruya_keyfile`); groups and keys it does not know
    /// are skipped. A text that reader refuses grants nothing here: Flatpak starts no app from it,
    /// and [`floor`] and [`render`] name the error. An override is read with [`read`].
    pub fn parse(metadata: &str) -> Context {
        Self::parse_valid(metadata).unwrap_or_default()
    }

    /// As [`Context::parse`]; `None` for a text that reader refuses: what the app asks for is not known.
    pub fn parse_valid(metadata: &str) -> Option<Context> {
        Keyfile::parse_lenient(metadata).ok().map(|f| Self::of(&f))
    }

    /// Of a parsed metadata or override file.
    fn of(file: &Keyfile) -> Context {
        let mut context = Context::default();
        if let Some(group) = file.group("Context") {
            let list = |key: &str| list_items(group.get(key).unwrap_or("")).into_iter();
            let entries = |key: &str| -> BTreeMap<String, bool> {
                list(key)
                    .map(|item| match item.strip_prefix('!') {
                        Some(name) => (name.to_owned(), false),
                        None => (item.to_owned(), true),
                    })
                    .collect()
            };
            context.shared = entries("shared");
            context.sockets = entries("sockets");
            context.devices = entries("devices");
            context.filesystems = list("filesystems")
                .map(|item| match item.strip_prefix('!') {
                    Some(entry) => (filesystem_path(entry).to_owned(), false),
                    None => (filesystem_path(item).to_owned(), true),
                })
                .collect();
            context.persistent = list("persistent").map(str::to_owned).collect();
        }
        if let Some(group) = file.group("Session Bus Policy") {
            context.session_bus = group
                .keys()
                .map(|name| (name.to_owned(), group.get(name).unwrap_or("").to_owned()))
                .collect();
        }
        context
    }

    /// The app with `over` on top: every entry the override names replaces the app's (Flatpak's
    /// merge of an override onto the metadata).
    pub fn merged(&self, over: &Context) -> Context {
        let mut out = self.clone();
        out.shared.extend(over.shared.clone());
        out.sockets.extend(over.sockets.clone());
        out.devices.extend(over.devices.clone());
        out.filesystems.extend(over.filesystems.clone());
        out.persistent.extend(over.persistent.clone());
        out.session_bus.extend(over.session_bus.clone());
        out
    }

    /// The permission keys this context grants, in contract order. Negated entries grant nothing.
    pub fn keys(&self) -> Vec<String> {
        let on = |list: &BTreeMap<String, bool>, name: &str| list.get(name) == Some(&true);
        let files = |key: &str| self.granted_paths(key).next().is_some();
        let flatpak_bus = matches!(
            self.session_bus
                .get("org.freedesktop.Flatpak")
                .map(String::as_str),
            Some("talk" | "own")
        );
        let granted = [
            on(&self.shared, "network"),
            files("home-files"),
            files("host-files"),
            on(&self.devices, "all"),
            on(&self.sockets, "pulseaudio"),
            on(&self.devices, "input"),
            on(&self.sockets, "session-bus") || flatpak_bus,
        ];
        KEYS.iter()
            .zip(granted)
            .filter(|(_, on)| *on)
            .map(|(key, _)| (*key).to_owned())
            .collect()
    }

    /// The granted filesystem paths that make up `key` ("home-files" or "host-files").
    fn granted_paths<'a>(&'a self, key: &'a str) -> impl Iterator<Item = &'a str> + 'a {
        self.filesystems
            .iter()
            .filter(move |(path, granted)| **granted && filesystem_key(path) == Some(key))
            .map(|(path, _)| path.as_str())
    }

    /// What this override withdraws, as the arguments that write it again ([`render`]): each
    /// negated entry, each bus name set to `none`, the controllers and GPU kept beside a
    /// withdrawal of all devices (`withdraw_args`), and the private folders the console may write
    /// (`escape::is_private_folder`). Every other entry is left out.
    pub fn withdrawal_args(&self) -> Vec<String> {
        let negated = |list: &BTreeMap<String, bool>, option: &str| -> Vec<String> {
            list.iter()
                .filter(|(_, granted)| !**granted)
                .map(|(name, _)| format!("{option}={name}"))
                .collect()
        };
        let mut args = negated(&self.shared, "--unshare");
        args.extend(negated(&self.sockets, "--nosocket"));
        args.extend(negated(&self.devices, "--nodevice"));
        if self.devices.get("all") == Some(&false) {
            args.extend(
                KEPT_DEVICES
                    .iter()
                    .filter(|d| self.devices.get(**d) == Some(&true))
                    .map(|d| format!("--device={d}")),
            );
        }
        args.extend(negated(&self.filesystems, "--nofilesystem"));
        args.extend(
            self.persistent
                .iter()
                .filter(|folder| escape::is_private_folder(folder))
                .map(|folder| format!("--persist={folder}")),
        );
        args.extend(
            self.session_bus
                .iter()
                .filter(|(_, policy)| policy.as_str() == "none")
                .map(|(name, _)| format!("--no-talk-name={name}")),
        );
        args
    }
}

/// `xdg-download:ro` -> `xdg-download` (`escape::split_mode`, the one reading of the mode).
fn filesystem_path(entry: &str) -> &str {
    escape::split_mode(entry).0
}

/// An override's text as a keyfile, within its own cap ([`OVERRIDE_MAX`]).
fn parse_override(over: &str) -> Result<Keyfile, KeyfileError> {
    Keyfile::parse_lenient_within(over, OVERRIDE_MAX)
}

/// The override `over`, or why it cannot be read: a caller must not take such a file for an empty
/// one.
pub fn read(over: &str) -> Result<Context, String> {
    parse_override(over)
        .map(|file| Context::of(&file))
        .map_err(unreadable("override"))
}

/// Which key a filesystem path belongs to: the whole system (`host`, `host-os`, `host-etc`, an
/// absolute path) is `host-files`; the home folder and what lies in it (`home`, `~/...`, every
/// `xdg-...` entry) is `home-files`, `xdg-run/...` included (the runtime folder, counted with the
/// home files); anything else none.
fn filesystem_key(path: &str) -> Option<&'static str> {
    if matches!(path, "host" | "host-os" | "host-etc") || path.starts_with('/') {
        Some("host-files")
    } else if path == "home" || path.starts_with('~') || path.starts_with("xdg-") {
        Some("home-files")
    } else {
        None
    }
}

/// The parts of all devices an app keeps when all devices are withdrawn: its controllers and its
/// GPU.
const KEPT_DEVICES: [&str; 2] = ["input", "dri"];

/// The sandbox floor of the app whose metadata reads as `metadata` (ADR-048 A15, RUY-1504): a
/// context that negates every entry of it that reaches outside the sandbox, the global override's
/// own tokens included (`escape::floor`, the one classifier; the global file is never read). The
/// app keeps at most `app.merged(&floor)`. Built with [`render`], the one mapping of negation
/// arguments to keyfile entries. A text the keyfile reader cannot read is an error.
pub fn floor(metadata: &str) -> Result<Context, String> {
    let negations = escape::floor(metadata).map_err(unreadable("metadata"))?;
    read(&render("", "", &negations)?)
}

/// The error of a text (`what`) the keyfile reader cannot read.
fn unreadable<E: std::fmt::Display>(what: &str) -> impl Fn(E) -> String + '_ {
    move |e| format!("the {what} cannot be read: {e}")
}

/// Why a key cannot be withdrawn or restored.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// Not a key of the contract, or one the app does not ask for (`invalid`).
    Invalid,
    /// A key the console leaves alone (`not-withdrawable`).
    NotWithdrawable,
}

/// What an app has, what the sandbox floor takes away and what an override took away
/// (Store1.xml, GetPermissions: the rule per key).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Permissions {
    /// What the app gets now: its metadata, the floor and the override on top, in contract order.
    /// An override written outside the Store can add keys; they are here as they are.
    pub effective: Vec<String>,
    /// Keys the app keeps under the floor that the override takes away, in contract order: an
    /// admin's withdrawals (or a hand-written override's), never a console key.
    pub withdrawn: Vec<String>,
    /// Keys of the app's metadata the console can withdraw here (whether withdrawn now or not),
    /// never a console key.
    pub withdrawable: Vec<String>,
    /// Keys of the app's metadata the floor takes away, in contract order. A key the floor takes
    /// only in part (`home` negated, `xdg-download` kept) is not one.
    pub console: Vec<String>,
}

/// The permissions of an app whose installed metadata reads as `app`, with its sandbox `floor`
/// ([`floor`]) and the override `over` on top (an empty context without one). `device_input`:
/// this console's Flatpak has `--device=input` (see [`device_input_supported`]).
pub fn permissions(
    app: &Context,
    floor: &Context,
    over: &Context,
    device_input: bool,
) -> Permissions {
    let asked = app.keys();
    let base = app.merged(floor);
    let kept = base.keys();
    let effective = base.merged(over).keys();
    let console: Vec<String> = asked
        .iter()
        .filter(|k| !kept.contains(k))
        .cloned()
        .collect();
    Permissions {
        withdrawn: kept
            .iter()
            .filter(|k| !effective.contains(k))
            .cloned()
            .collect(),
        withdrawable: asked
            .iter()
            .filter(|k| !console.contains(k) && withdraw_args(app, k, device_input).is_ok())
            .cloned()
            .collect(),
        console,
        effective,
    }
}

/// Whether the console withdraws `key` at all, for an app that asks for it. Audio carries output
/// and microphone in one socket (no switch that would take both, RUY-80); a console's controllers
/// are never taken away; all devices only where Flatpak can keep the controllers
/// (`--device=input`). The session bus has no withdrawal of its own: the sandbox floor takes it
/// from every app that asks (`console`, RUY-1504), so it is no key an admin changes.
fn withdrawable(key: &str, device_input: bool) -> Result<(), Refusal> {
    match key {
        "network" | "home-files" | "host-files" => Ok(()),
        "all-devices" if device_input => Ok(()),
        "all-devices" | "audio" | "gamepad" => Err(Refusal::NotWithdrawable),
        _ => Err(Refusal::Invalid),
    }
}

/// The arguments of `flatpak override --system <args> <id>` that withdraw `key` from an app whose
/// permissions are `current` (its metadata, with any override on top), or why it cannot be.
/// Only negations, except `--device=input` and `--device=dri` with `--nodevice=all`: both are a
/// part of all devices, so the app keeps its controllers and its GPU (a game without it is broken)
/// and gains nothing. Each is written only when `current` names it nowhere: an app that asks for
/// it on its own keeps it without the override, and one an override negated stays negated. A file
/// key takes every path that makes it up (`home` and `xdg-download` are both home files), so the
/// key is really gone afterwards.
pub fn withdraw_args(
    current: &Context,
    key: &str,
    device_input: bool,
) -> Result<Vec<String>, Refusal> {
    withdrawable(key, device_input)?;
    let args = match key {
        "network" => vec!["--unshare=network".to_owned()],
        "all-devices" => std::iter::once("--nodevice=all".to_owned())
            .chain(
                KEPT_DEVICES
                    .iter()
                    .filter(|d| !current.devices.contains_key(**d))
                    .map(|d| format!("--device={d}")),
            )
            .collect(),
        _ => current
            .granted_paths(key)
            .map(|path| format!("--nofilesystem={path}"))
            .collect(),
    };
    Ok(args)
}

/// The arguments that withdraw `keys` again from an app with no override (`base`: its metadata
/// under its sandbox floor): what a restore writes with the floor ([`render`]). Keys the console
/// does not withdraw are skipped.
pub fn rewithdraw_args(base: &Context, keys: &[String], device_input: bool) -> Vec<String> {
    keys.iter()
        .filter_map(|k| withdraw_args(base, k, device_input).ok())
        .flatten()
        .collect()
}

/// The entries of one list as [`render_beside`] builds it: one per name, the last one put, where it
/// was put.
#[derive(Default)]
struct Entries {
    put: usize,
    by_name: BTreeMap<String, (usize, String)>,
}

impl Entries {
    fn put(&mut self, name: &str, entry: String) {
        self.put += 1;
        self.by_name.insert(name.to_owned(), (self.put, entry));
    }

    fn in_order(self) -> Vec<String> {
        let mut entries: Vec<(usize, String)> = self.by_name.into_values().collect();
        entries.sort_unstable();
        entries.into_iter().map(|(_, entry)| entry).collect()
    }
}

/// Whether the argument `negation` lays an empty folder into a folder of `kept` (amendment (o)
/// point 6).
fn inside(kept: &escape::KeptGrants, negation: &str) -> bool {
    negation
        .strip_prefix("--nofilesystem=")
        .is_some_and(|path| kept.above(path).is_some())
}

/// The whole override of an app: `withdrawals` (`withdraw_args`, `rewithdraw_args`,
/// `Context::withdrawal_args`), then its sandbox floor, the negations `escape::negations` finds in
/// the `metadata` about to run and in the grants of the override there now (`over`), so an escape
/// written into it by hand is negated too (but not inside a folder `metadata` keeps, where it only
/// goes). A later argument of the same entry replaces an earlier
/// one. The app's private folders (`persistent`, amendment (o) point 3) are those `metadata`
/// needs (`escape::private_folders`) and those of `withdrawals`, except a folder on which
/// `metadata` keeps a grant. Only negations, the kept devices and such folders are taken (anything
/// else is an error), so the result never grants an escape; "" when there is nothing to write. A
/// text the keyfile reader cannot read is an error, the result included: the caller writes nothing
/// and fails.
pub fn render(metadata: &str, over: &str, withdrawals: &[String]) -> Result<String, String> {
    render_beside(metadata, "", over, withdrawals)
}

/// [`render`] for the moment before `metadata` is deployed over the version whose metadata is
/// `running` ("" for none): a private folder that version needs stays, though `metadata` keeps a
/// grant on it, because a deploy that fails leaves that version running under this override.
/// Beside the grant it does no harm meanwhile: Flatpak mounts the host's folder over it.
/// [`settle_args`] drops it afterwards.
pub fn render_beside(
    metadata: &str,
    running: &str,
    over: &str,
    withdrawals: &[String],
) -> Result<String, String> {
    let hand = parse_override(over).map_err(unreadable("override"))?;
    let file = Keyfile::parse_lenient(metadata).map_err(unreadable("metadata"))?;
    let kept_grants = escape::KeptGrants::of(&file);
    // Sorted, each once: the same inputs always render the same text. A grant of `over` goes with
    // or without its negation; one inside a folder `metadata` keeps would be point 6's empty folder.
    let floor: BTreeSet<String> = escape::negations_in(&hand)
        .into_iter()
        .filter(|negation| !inside(&kept_grants, negation))
        .chain(escape::negations_in(&file))
        .collect();
    let mut private = escape::private_folders(metadata).map_err(unreadable("metadata"))?;
    // An installed version that cannot be read has no say: its update may be the repair.
    let needed = escape::private_folders(running).unwrap_or_default();
    let kept: BTreeSet<String> = escape::kept_folders(metadata)
        .map_err(unreadable("metadata"))?
        .difference(&needed)
        .cloned()
        .collect();
    // `[Context]` lists in Flatpak's order of keys, then the bus names.
    let mut lists: [(&str, Entries); 4] = [
        ("shared", Entries::default()),
        ("sockets", Entries::default()),
        ("devices", Entries::default()),
        ("filesystems", Entries::default()),
    ];
    let mut bus = Entries::default();
    for arg in withdrawals.iter().chain(&floor) {
        let (option, name) = arg
            .split_once('=')
            .filter(|(_, name)| !name.is_empty())
            .ok_or_else(|| format!("not a withdrawal: {arg}"))?;
        let (key, entry) = match option {
            "--unshare" => ("shared", format!("!{name}")),
            "--nosocket" => ("sockets", format!("!{name}")),
            "--nodevice" => ("devices", format!("!{name}")),
            "--device" if KEPT_DEVICES.contains(&name) => ("devices", name.to_owned()),
            "--nofilesystem" => ("filesystems", format!("!{name}")),
            "--persist" if escape::is_private_folder(name) => {
                private.insert(name.to_owned());
                continue;
            }
            "--no-talk-name" => {
                bus.put(name, format!("{name}=none"));
                continue;
            }
            _ => return Err(format!("not a withdrawal: {arg}")),
        };
        if let Some((_, list)) = lists.iter_mut().find(|(k, _)| *k == key) {
            list.put(name, entry);
        }
    }
    let private: Vec<String> = private.difference(&kept).cloned().collect();
    let lists: Vec<(&str, Vec<String>)> = lists
        .into_iter()
        .map(|(key, entries)| (key, entries.in_order()))
        .chain([("persistent", private)])
        .collect();
    let bus = bus.in_order();
    let mut out = String::new();
    if lists.iter().any(|(_, list)| !list.is_empty()) {
        out.push_str("[Context]\n");
        for (key, list) in lists.iter().filter(|(_, list)| !list.is_empty()) {
            let items: String = list.iter().map(|e| format!("{e};")).collect();
            out.push_str(&format!("{key}={items}\n"));
        }
    }
    if !bus.is_empty() {
        if !out.is_empty() {
            out.push('\n');
        }
        out.push_str("[Session Bus Policy]\n");
        for policy in &bus {
            out.push_str(&format!("{policy}\n"));
        }
    }
    // Nothing is written that could not be read back: no later floor would reach it.
    parse_override(&out).map_err(unreadable("new override"))?;
    Ok(out)
}

/// The override an install, update or rollback leaves before `metadata` is deployed over `running`
/// ([`render_beside`]): every withdrawal of `over`, the override there now, stays. One over
/// [`DEPLOY_MAX`] is an error: each version leaves its own negations behind, and there must stay
/// room for a later floor.
pub fn render_for_deploy(metadata: &str, running: &str, over: &str) -> Result<String, DeployError> {
    let kept = read(over)
        .map_err(DeployError::Unreadable)?
        .withdrawal_args();
    let keyfile = render_beside(metadata, running, over, &kept).map_err(DeployError::Unreadable)?;
    if keyfile.len() > DEPLOY_MAX {
        return Err(DeployError::TooLong(keyfile.len()));
    }
    Ok(keyfile)
}

/// Why [`render_for_deploy`] has no override for a version.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DeployError {
    /// Its length in bytes, over [`DEPLOY_MAX`].
    TooLong(usize),
    /// The metadata or the override cannot be read, in words.
    Unreadable(String),
}

impl std::fmt::Display for DeployError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            // A restore writes the override anew from the floor and the keys that stay withdrawn.
            DeployError::TooLong(bytes) => write!(
                f,
                "it would be {bytes} bytes, more than the {DEPLOY_MAX} an override may have before \
                 a deploy (restoring one withdrawn permission drops what earlier versions left and \
                 keeps the others withdrawn; a reset gives all of them back)"
            ),
            DeployError::Unreadable(why) => f.write_str(why),
        }
    }
}

/// [`render`] for an installed app, whose metadata is `installed`. While a job is about to deploy
/// `next` over it, also what `next` needs beside it ([`render_beside`]), because either of the two
/// may be the one that runs under the override.
pub fn render_installed(
    installed: &str,
    next: Option<&str>,
    over: &str,
    withdrawals: &[String],
) -> Result<String, String> {
    let now = render(installed, over, withdrawals)?;
    let Some(next) = next else {
        return Ok(now);
    };
    // `now` has negated the grants of `over` already.
    render_beside(next, installed, "", &read(&now)?.withdrawal_args())
}

/// What is left of the withdrawals of an override (`over`) for the version installed now, whose
/// metadata reads as `metadata`: without the negations that lie inside a folder it keeps, each an
/// empty folder that loses what the app writes there (amendment (o) point 6), and without the
/// private folders it keeps a grant on. Whichever version or hand they came from: they take nothing
/// away that the kept folder does not give. `None` when there is neither, so nothing is written.
pub fn settle_args(metadata: &str, over: &str) -> Result<Option<Vec<String>>, String> {
    let kept = escape::kept_folders(metadata).map_err(unreadable("metadata"))?;
    let file = Keyfile::parse_lenient(metadata).map_err(unreadable("metadata"))?;
    let kept_grants = escape::KeptGrants::of(&file);
    let mut left = Vec::new();
    let mut gone = false;
    for arg in read(over)?.withdrawal_args() {
        let stale = match arg.split_once('=') {
            Some(("--persist", folder)) => kept.contains(folder),
            _ => inside(&kept_grants, &arg),
        };
        if stale {
            gone = true;
        } else {
            left.push(arg);
        }
    }
    Ok(gone.then_some(left))
}

/// The override that brings an installed app to today's sandbox floor (amendment (p)), or `None`
/// when `over`, the one there now, holds it already: the floor of its metadata `installed` (and of
/// `next`, see [`render_installed`]) and the withdrawals of `over` that [`settle_args`] leaves.
/// Compared by what the two take away, not by their text: Flatpak writes the same withdrawals in
/// its own order, and an entry someone wrote by hand is no reason to write, unless it grants an
/// escape. An override that is written is the renderer's whole, so other hand-written entries go
/// with it, as at an update. A text that cannot be read is an error: nothing is written.
pub fn bring_up(installed: &str, next: Option<&str>, over: &str) -> Result<Option<String>, String> {
    let hand = parse_override(over).map_err(unreadable("override"))?;
    let taken = Context::of(&hand).withdrawal_args();
    let left = settle_args(installed, over)?.unwrap_or_else(|| taken.clone());
    let keyfile = render_installed(installed, next, over, &left)?;
    let grants_an_escape = !escape::floor_in(&hand).is_empty();
    let right = !grants_an_escape && read(&keyfile)?.withdrawal_args() == taken;
    Ok((!right).then_some(keyfile))
}

/// Whether the Flatpak that printed `version` (`flatpak --version`: "Flatpak 1.18.4") has
/// `--device=input`, which came with 1.15.6. Unreadable text counts as no.
pub fn device_input_supported(version: &str) -> bool {
    let Some(number) = version
        .split_whitespace()
        .find(|w| w.starts_with(|c: char| c.is_ascii_digit()))
    else {
        return false;
    };
    let mut parts = number.split('.').map(|p| p.parse::<u32>().ok());
    let (Some(Some(major)), Some(Some(minor)), patch) = (parts.next(), parts.next(), parts.next())
    else {
        return false;
    };
    let patch = patch.flatten().unwrap_or(0);
    (major, minor, patch) >= (1, 15, 6)
}

#[cfg(test)]
mod tests {
    use super::*;

    const RACER: &str = "[Application]\nname=org.example.Racer\n\n[Context]\nshared=network;ipc;\nsockets=wayland;pulseaudio;\ndevices=all;\nfilesystems=home;xdg-download:ro;/media;\n";

    fn keys(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| (*s).to_owned()).collect()
    }

    fn args(list: &[&str]) -> Vec<String> {
        keys(list)
    }

    /// `permissions` of a metadata and an override text, under the metadata's sandbox floor.
    fn perms(metadata: &str, over: &str, device_input: bool) -> Permissions {
        permissions(
            &Context::parse(metadata),
            &floor(metadata).unwrap(),
            &Context::parse(over),
            device_input,
        )
    }

    #[test]
    fn without_an_override_the_effective_set_is_the_apps() {
        let p = perms(RACER, "", true);
        assert_eq!(
            p.effective,
            keys(&[
                "network",
                "home-files",
                "host-files",
                "all-devices",
                "audio"
            ])
        );
        assert!(p.withdrawn.is_empty());
        assert_eq!(
            p.withdrawable,
            keys(&["network", "home-files", "host-files", "all-devices"])
        );
    }

    #[test]
    fn an_override_takes_its_keys_away_and_reports_them() {
        // What `flatpak override --system --unshare=network --nodevice=all --device=input` writes.
        let over = "[Context]\nshared=!network;\ndevices=!all;input;\n";
        let p = perms(RACER, over, true);
        // Controllers stay: input is a part of all devices, so `gamepad` shows up as effective.
        assert_eq!(
            p.effective,
            keys(&["home-files", "host-files", "audio", "gamepad"])
        );
        assert_eq!(p.withdrawn, keys(&["network", "all-devices"]));
    }

    #[test]
    fn each_withdrawable_key_has_its_exact_arguments() {
        let app = Context::parse(RACER);
        assert_eq!(
            withdraw_args(&app, "network", true),
            Ok(args(&["--unshare=network"]))
        );
        assert_eq!(
            withdraw_args(&app, "all-devices", true),
            Ok(args(&["--nodevice=all", "--device=input", "--device=dri"]))
        );
        assert_eq!(
            withdraw_args(&app, "host-files", true),
            Ok(args(&["--nofilesystem=/media"]))
        );
        // Every path that makes the key, the mode cut off.
        assert_eq!(
            withdraw_args(&app, "home-files", true),
            Ok(args(&[
                "--nofilesystem=home",
                "--nofilesystem=xdg-download"
            ]))
        );
        let host = Context::parse("[Context]\nfilesystems=host;\n");
        assert_eq!(
            withdraw_args(&host, "host-files", true),
            Ok(args(&["--nofilesystem=host"]))
        );
    }

    #[test]
    fn a_withdrawn_file_key_is_really_gone() {
        // Withdrawing `home` alone would leave `xdg-download`, and with it the key.
        let over = "[Context]\nfilesystems=!home;!xdg-download;\n";
        let p = perms(RACER, over, true);
        assert!(!p.effective.contains(&"home-files".to_owned()));
        assert_eq!(p.withdrawn, keys(&["home-files"]));
        let half = perms(RACER, "[Context]\nfilesystems=!home;\n", true);
        assert!(half.effective.contains(&"home-files".to_owned()));
        assert!(half.withdrawn.is_empty());
    }

    #[test]
    fn input_comes_with_withdrawing_all_devices_only() {
        let app = Context::parse(RACER);
        for key in ["network", "home-files", "host-files"] {
            let list = withdraw_args(&app, key, true).unwrap();
            assert!(!list.iter().any(|a| a.contains("input")), "{key}: {list:?}");
            assert!(
                list.iter()
                    .all(|a| a.starts_with("--no") || a.starts_with("--unshare")),
                "{key} only negates: {list:?}"
            );
        }
        assert!(withdraw_args(&app, "all-devices", true)
            .unwrap()
            .contains(&"--device=input".to_owned()));
    }

    #[test]
    fn withdrawing_all_devices_keeps_only_the_input_and_gpu_that_came_with_them() {
        // Asked for on their own, input and dri stay without the override writing them.
        let own = Context::parse("[Context]\ndevices=all;input;dri;\n");
        assert_eq!(
            withdraw_args(&own, "all-devices", true),
            Ok(args(&["--nodevice=all"]))
        );
        // An override that negated the GPU keeps it negated: the withdrawal never grants it back.
        let app = Context::parse(RACER);
        let now = app.merged(&Context::parse("[Context]\ndevices=!dri;\n"));
        assert_eq!(
            withdraw_args(&now, "all-devices", true),
            Ok(args(&["--nodevice=all", "--device=input"]))
        );
        // What the override then grants is no key beyond the controllers.
        let over = "[Context]\ndevices=!all;input;dri;\n";
        assert_eq!(
            perms(RACER, over, true).effective,
            keys(&["network", "home-files", "host-files", "audio", "gamepad"])
        );
    }

    #[test]
    fn audio_and_gamepad_are_not_withdrawable() {
        let all = "[Context]\nsockets=pulseaudio;\ndevices=input;all;\n";
        let app = Context::parse(all);
        for key in ["audio", "gamepad"] {
            assert_eq!(
                withdraw_args(&app, key, true),
                Err(Refusal::NotWithdrawable),
                "{key}"
            );
        }
        let p = perms(all, "", true);
        assert_eq!(p.withdrawable, keys(&["all-devices"]));
        assert!(p.console.is_empty());
    }

    // ---- The console's withdrawals: the sandbox floor (RUY-1504) ----

    #[test]
    fn the_session_bus_is_the_floors_never_a_hard_coded_refusal() {
        for metadata in [
            "[Context]\nsockets=pulseaudio;session-bus;\n",
            "[Context]\nsockets=pulseaudio;\n\n[Session Bus Policy]\norg.freedesktop.Flatpak=talk\n",
        ] {
            let p = perms(metadata, "", true);
            assert_eq!(p.console, keys(&["session-bus"]), "{metadata}");
            assert_eq!(p.effective, keys(&["audio"]), "{metadata}");
            assert!(
                p.withdrawn.is_empty() && p.withdrawable.is_empty(),
                "{metadata}"
            );
            // Without a floor the key is the app's: no rule of its own refuses it as fixed.
            let app = Context::parse(metadata);
            let bare = permissions(&app, &Context::default(), &Context::default(), true);
            assert!(bare.console.is_empty(), "{metadata}");
            assert_eq!(bare.effective, keys(&["audio", "session-bus"]));
            assert_ne!(
                withdraw_args(&app, "session-bus", true),
                Err(Refusal::NotWithdrawable)
            );
        }
    }

    #[test]
    fn a_key_the_floor_takes_whole_is_console_and_in_part_stays() {
        // `home` (the global's token) and `xdg-run/x` (a per-app escape) are all its home files.
        let whole = perms(
            "[Context]\nfilesystems=home;xdg-run/x:ro;/opt/x;\n",
            "",
            true,
        );
        assert_eq!(whole.console, keys(&["home-files"]));
        assert_eq!(whole.effective, keys(&["host-files"]));
        assert_eq!(whole.withdrawable, keys(&["host-files"]));
        // `home` negated, `xdg-download` kept: the key stays, and it is the admin's to withdraw.
        let partly = "[Context]\nfilesystems=home;xdg-download;\n";
        let part = perms(partly, "", true);
        assert!(part.console.is_empty());
        assert_eq!(part.effective, keys(&["home-files"]));
        assert_eq!(part.withdrawable, keys(&["home-files"]));
        // Withdrawn under the floor: only what the floor leaves is negated.
        let base = Context::parse(partly).merged(&floor(partly).unwrap());
        assert_eq!(
            withdraw_args(&base, "home-files", true),
            Ok(args(&["--nofilesystem=xdg-download"]))
        );
        let gone = perms(partly, "[Context]\nfilesystems=!xdg-download;\n", true);
        assert_eq!(gone.withdrawn, keys(&["home-files"]));
        assert!(gone.console.is_empty() && gone.effective.is_empty());
    }

    #[test]
    fn a_floor_negation_in_the_apps_override_is_no_withdrawal() {
        // What the ready hook writes for an app whose only home files are a per-app escape.
        let metadata = "[Context]\nshared=network;\nfilesystems=xdg-run/x;\n";
        let p = perms(metadata, "[Context]\nfilesystems=!xdg-run/x;\n", true);
        assert!(p.withdrawn.is_empty(), "{:?}", p.withdrawn);
        assert_eq!(p.console, keys(&["home-files"]));
        assert_eq!(p.effective, keys(&["network"]));
        // With an admin's withdrawal beside it, that one alone is reported.
        let over = "[Context]\nshared=!network;\nfilesystems=!xdg-run/x;\n";
        let both = perms(metadata, over, true);
        assert_eq!(both.withdrawn, keys(&["network"]));
        assert_eq!(both.console, keys(&["home-files"]));
    }

    #[test]
    fn the_floor_is_a_context_of_negations_and_fails_on_unreadable_metadata() {
        let f =
            floor("[Context]\nsockets=session-bus;wayland;\nfilesystems=host;/opt/x;\n").unwrap();
        assert_eq!(
            f,
            Context::parse("[Context]\nsockets=!session-bus;\nfilesystems=!host;\n")
        );
        assert_eq!(floor("").unwrap(), Context::default());
        assert!(floor("[Context]\nnot a line\n").is_err());
    }

    #[test]
    fn all_devices_needs_device_input() {
        let app = Context::parse(RACER);
        assert_eq!(
            withdraw_args(&app, "all-devices", false),
            Err(Refusal::NotWithdrawable)
        );
        assert!(!perms(RACER, "", false)
            .withdrawable
            .contains(&"all-devices".to_owned()));
        assert!(device_input_supported("Flatpak 1.18.4\n"));
        assert!(device_input_supported("Flatpak 1.15.6"));
        assert!(device_input_supported("Flatpak 2.0"));
        assert!(!device_input_supported("Flatpak 1.15.5"));
        assert!(!device_input_supported("Flatpak 1.14.10"));
        assert!(!device_input_supported(""));
        assert!(!device_input_supported("flatpak: command not found"));
    }

    #[test]
    fn unknown_keys_are_invalid() {
        let app = Context::parse(RACER);
        assert_eq!(withdraw_args(&app, "camera", true), Err(Refusal::Invalid));
        assert_eq!(withdraw_args(&app, "", true), Err(Refusal::Invalid));
    }

    #[test]
    fn a_foreign_override_is_reported_as_it_is() {
        // Written by hand: sound taken, the network given to an app that does not ask for it.
        let app = "[Context]\nsockets=pulseaudio;\n";
        let over = "[Context]\nshared=network;\nsockets=!pulseaudio;\n";
        let p = perms(app, over, true);
        assert_eq!(p.effective, keys(&["network"]));
        assert_eq!(p.withdrawn, keys(&["audio"]));
        assert!(
            p.withdrawable.is_empty(),
            "nothing of the app's own can be withdrawn here"
        );
    }

    #[test]
    fn the_session_bus_policy_is_merged_too() {
        // Without a floor (which takes this name from every app): the merge alone.
        let app = Context::parse("[Session Bus Policy]\norg.freedesktop.Flatpak=talk\n");
        let none = Context::default();
        assert_eq!(
            permissions(&app, &none, &none, true).effective,
            keys(&["session-bus"])
        );
        let over = Context::parse("[Session Bus Policy]\norg.freedesktop.Flatpak=none\n");
        let p = permissions(&app, &none, &over, true);
        assert!(p.effective.is_empty());
        assert_eq!(p.withdrawn, keys(&["session-bus"]));
    }

    #[test]
    fn a_restore_withdraws_the_other_keys_again() {
        let app = Context::parse(RACER);
        let rest = rewithdraw_args(&app, &keys(&["network", "audio", "all-devices"]), true);
        // audio is skipped: the console does not withdraw it.
        assert_eq!(
            rest,
            args(&[
                "--unshare=network",
                "--nodevice=all",
                "--device=input",
                "--device=dri"
            ])
        );
        assert!(rewithdraw_args(&app, &[], true).is_empty());
    }

    // ---- The one renderer (RUY-1482) ----

    #[test]
    fn render_writes_the_withdrawals_then_the_floor_of_metadata_and_override() {
        let metadata = "[Context]\nshared=network;\nfilesystems=xdg-run/x;/run/media;home;\n\n\
                        [Session Bus Policy]\norg.freedesktop.*=talk\n";
        // A hand-written grant of an escape in the override is negated too.
        let over = "[Context]\nfilesystems=/run/dbus:ro;\n";
        let withdrawals = args(&[
            "--unshare=network",
            "--nodevice=all",
            "--device=input",
            "--device=dri",
        ]);
        assert_eq!(
            render(metadata, over, &withdrawals),
            Ok("[Context]\nshared=!network;\ndevices=!all;input;dri;\n\
                filesystems=!/run/dbus;!xdg-run/x;\n\n\
                [Session Bus Policy]\norg.freedesktop.*=none\n"
                .to_owned())
        );
        assert_eq!(render("", "", &[]), Ok(String::new()));
        assert_eq!(
            render("", "", &args(&["--no-talk-name=a.b.*"])),
            Ok("[Session Bus Policy]\na.b.*=none\n".to_owned())
        );
    }

    /// A blank is a part of its entry: the override names the entry Flatpak has, and says the same
    /// when it is read back and written again.
    #[test]
    fn a_negation_with_a_blank_survives_the_way_back() {
        let metadata = "[Context]\nfilesystems=~/X/x ;~/Y/y\u{a0};~/.config/z:ro ;xdg-run/a\t";
        let over = render(metadata, "", &[]).unwrap();
        assert_eq!(
            over,
            "[Context]\nfilesystems=!xdg-run/a\t;!~/.config/z;!~/X/x ;!~/Y/y\u{a0};\n\
             persistent=X;Y;\n"
        );
        let held = Context::parse(&over).withdrawal_args();
        assert!(
            held.contains(&"--nofilesystem=~/X/x ".to_owned()),
            "{held:?}"
        );
        // From the override alone, as an update that asks for none of them keeps it.
        assert_eq!(render("", &over, &held), Ok(over.clone()));
        assert!(Context::parse(metadata)
            .merged(&Context::parse(&over))
            .keys()
            .is_empty());
    }

    #[test]
    fn render_takes_an_entry_once_the_later_one_winning() {
        assert_eq!(
            render(
                "[Context]\nfilesystems=xdg-run/x;\n",
                "",
                &args(&[
                    "--nofilesystem=xdg-run/x",
                    "--nodevice=input",
                    "--device=input"
                ])
            ),
            Ok("[Context]\ndevices=input;\nfilesystems=!xdg-run/x;\n".to_owned())
        );
    }

    #[test]
    fn render_never_writes_a_grant() {
        for grant in [
            "--filesystem=home",
            "--share=network",
            "--socket=session-bus",
            "--talk-name=org.freedesktop.Flatpak",
            "--device=all",
            "--nofilesystem=",
            "network",
            "--persist=",
            "--persist=.",
            "--persist=..",
            "--persist=.config",
            "--persist=Games/Heroic",
            "--persist=/",
            "--persist=a\\b",
        ] {
            assert!(render("", "", &args(&[grant])).is_err(), "{grant}");
        }
    }

    /// Amendment (o) point 3: a private folder for each withdrawn writable entry, once.
    #[test]
    fn render_writes_the_private_folders() {
        let metadata = "[Context]\nfilesystems=~/Games/Heroic;home/Games/x:create;xdg-documents/a;\
                        ~/Documents/b;~/Mods/x:ro;xdg-music;~/.config/x;\n";
        assert_eq!(
            render(metadata, "", &[]),
            Ok(
                "[Context]\nfilesystems=!home/Games/x;!xdg-documents/a;!~/.config/x;\
                !~/Documents/b;!~/Games/Heroic;!~/Mods/x;\npersistent=Documents;Games;\n"
                    .to_owned()
            )
        );
        // One the override holds stays, unless the app keeps a grant on that folder.
        let held = args(&["--persist=Old", "--persist=Music"]);
        assert_eq!(
            render("[Context]\nfilesystems=xdg-music:ro;\n", "", &held),
            Ok("[Context]\npersistent=Old;\n".to_owned())
        );
    }

    #[test]
    fn a_private_folder_the_running_version_needs_stays_until_the_deploy_is_over() {
        let v1 = "[Context]\nfilesystems=~/Games/Heroic;\n";
        let v2 = "[Context]\nfilesystems=~/Games;\n";
        let over = render(v1, "", &[]).unwrap();
        let held = Context::parse(&over).withdrawal_args();
        assert_eq!(
            held,
            args(&["--nofilesystem=~/Games/Heroic", "--persist=Games"])
        );
        assert_eq!(render_beside(v2, v1, &over, &held), Ok(over.clone()));
        assert_eq!(
            render_beside(v2, "no keyfile", "", &[]),
            Ok(String::new()),
            "an unreadable installed version does not stop its update"
        );
        // Deployed: neither is left, and nothing lies over a part of the folder it keeps.
        assert_eq!(settle_args(v2, &over), Ok(Some(vec![])));
        // Not deployed: the version there still needs both.
        assert_eq!(settle_args(v1, &over), Ok(None));
        // An admin's withdrawal and the negations that harm nothing stay.
        let more = "[Context]\nshared=!network;\nfilesystems=!~/Games/Heroic;!~/Mods/x;\n\
                    persistent=Games;Mods;\n";
        assert_eq!(
            settle_args(v2, more),
            Ok(Some(args(&[
                "--unshare=network",
                "--nofilesystem=~/Mods/x",
                "--persist=Mods"
            ])))
        );
        // Wherever a negation came from, inside a kept folder it only loses data.
        let own = "[Context]\nfilesystems=!~/Games/mine;\n";
        assert_eq!(settle_args(v2, own), Ok(Some(vec![])));
        // The withdrawal of the kept folder itself is an admin's: it stays.
        let whole = "[Context]\nfilesystems=!~/Games;\n";
        assert_eq!(settle_args(v2, whole), Ok(None));
        assert!(settle_args("no keyfile", "").is_err());
    }

    /// Numbers from a fixed seed (SplitMix64), so a failure is the same on every run.
    struct Numbers(u64);

    impl Numbers {
        fn below(&mut self, n: usize) -> usize {
            self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
            let mut z = self.0;
            z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
            z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
            ((z ^ (z >> 31)) % n as u64) as usize
        }

        /// A metadata, or with `negations` an override as somebody may have written it.
        fn keyfile(&mut self, negations: bool) -> String {
            const FILES: [&str; 20] = [
                "~/Games",
                "home/Games",
                "~/Games/Heroic",
                "~/Games/x/y",
                "~/Mods/a",
                "~/Mods",
                "xdg-documents",
                "~/Documents",
                "xdg-documents/x",
                "home",
                "host",
                "xdg-run/x",
                "~/.config/x",
                "~/.x",
                "/run/media",
                "/run/media/p1/DISK/x",
                "/tmp",
                "/tmp/x",
                "/sys",
                "xdg-music",
            ];
            let group = |rng: &mut Self, key: &str, from: &[&str], most: usize| -> String {
                let items: String = (0..rng.below(most + 1))
                    .map(|_| {
                        let not = if negations && rng.below(3) > 0 {
                            "!"
                        } else {
                            ""
                        };
                        let mode = if key == "filesystems" && not.is_empty() {
                            ["", ":ro", ":create"][rng.below(3)]
                        } else {
                            ""
                        };
                        format!("{not}{}{mode};", from[rng.below(from.len())])
                    })
                    .collect();
                format!("{key}={items}\n")
            };
            let mut text = "[Context]\n".to_owned();
            text += &group(self, "shared", &["network", "ipc"], 2);
            text += &group(self, "sockets", &["wayland", "session-bus"], 2);
            text += &group(self, "devices", &["all", "input", "dri"], 3);
            text += &group(self, "filesystems", &FILES, 5);
            if negations {
                let folders = ["Games", "Mods", "Documents"];
                let own: String = (0..self.below(3))
                    .map(|_| format!("{};", folders[self.below(3)]))
                    .collect();
                text += &format!("persistent={own}\n");
            }
            text += "[Session Bus Policy]\n";
            for name in ["org.freedesktop.Flatpak", "org.freedesktop.*", "org.a.B"] {
                if self.below(3) == 0 {
                    text += &format!("{name}={}\n", ["talk", "none"][self.below(2)]);
                }
            }
            text
        }
    }

    /// Whatever the app asks for and whatever its override holds, with and without a version about
    /// to be deployed: one pass is enough, nothing the versions need is missing, no escape is
    /// granted, and only what amendment (o) settles is taken from the withdrawals.
    #[test]
    fn one_pass_brings_any_override_up() {
        let mut rng = Numbers(2225);
        for round in 0..3_000 {
            let (app, over) = (rng.keyfile(false), rng.keyfile(true));
            let next = (rng.below(3) == 0).then(|| rng.keyfile(false));
            let name = format!("round {round}\n{app}\nnext: {next:?}\n\n{over}");
            let up = bring_up(&app, next.as_deref(), &over).unwrap();
            let end = up.unwrap_or_else(|| over.clone());
            assert_eq!(bring_up(&app, next.as_deref(), &end), Ok(None), "{name}");
            assert!(escape::floor(&end).unwrap().is_empty(), "{name}\n{end}");
            let has = Context::parse(&end).withdrawal_args();
            for version in std::iter::once(&app).chain(&next) {
                for needed in escape::negations(version).unwrap() {
                    assert!(has.contains(&needed), "{needed}: {name}\n{end}");
                }
                for folder in escape::private_folders(version).unwrap() {
                    let needed = format!("--persist={folder}");
                    assert!(has.contains(&needed), "{needed}: {name}\n{end}");
                }
            }
            let file = Keyfile::parse_lenient(&app).unwrap();
            let kept = escape::KeptGrants::of(&file);
            let needed: Vec<String> = std::iter::once(&app)
                .chain(&next)
                .flat_map(|version| escape::negations(version).unwrap())
                .collect();
            for left in has.iter().filter(|arg| inside(&kept, arg)) {
                assert!(needed.contains(left), "{left} hides a part: {name}\n{end}");
            }
            for taken in Context::parse(&over).withdrawal_args() {
                assert!(
                    has.contains(&taken)
                        || taken.starts_with("--persist=")
                        || inside(&kept, &taken),
                    "{taken}: {name}\n{end}"
                );
            }
        }
    }

    /// The start of the console waits for this work on every installed app, and an app chooses its
    /// own metadata, up to the reader's cap: four times the text is about four times the work, not
    /// sixteen, for every way to fill it. Two times on the same machine are compared, each the best
    /// of several runs, so no limit in seconds is in it.
    #[test]
    fn the_work_for_an_app_grows_with_its_metadata_not_with_its_square() {
        type Shape = fn(usize) -> String;
        let shapes: [(&str, Shape); 6] = [
            ("entries below a folder", |i| format!("~/{i:x}/a;")),
            ("kept folders and one below each", |i| {
                if i % 2 == 0 {
                    format!("~/{i:x};")
                } else {
                    format!("~/{:x}/a;", i - 1)
                }
            }),
            ("kept folders", |i| format!("~/{i:x};")),
            ("one deep path", |i| {
                if i == 0 {
                    "~/a".to_owned()
                } else {
                    "/a".to_owned()
                }
            }),
            ("bus names", |i| format!("\nn{i:x}=none")),
            ("groups", |i| format!("\n[g{i:x}]")),
        ];
        let best = |app: &str, over: &str| {
            (0..7)
                .map(|_| {
                    let start = std::time::Instant::now();
                    escape::nested_grants(app).unwrap();
                    bring_up(app, None, over).unwrap();
                    // An override that grants all of it by hand.
                    bring_up(app, None, app).unwrap();
                    start.elapsed()
                })
                .min()
                .unwrap()
        };
        for (name, item) in shapes {
            let of_size = |bytes: usize| {
                let head = if name == "bus names" {
                    "[Session Bus Policy]"
                } else {
                    "[Context]\nfilesystems="
                };
                let mut text = head.to_owned();
                for i in 0.. {
                    let item = item(i);
                    if text.len() + item.len() > bytes {
                        break;
                    }
                    text += &item;
                }
                // The override is right already, as at most starts.
                let over = bring_up(&text, None, "").unwrap().unwrap_or_default();
                // Bus names in the override too: an app's own `none` is no withdrawal of ours.
                let over = if name == "bus names" {
                    text.clone()
                } else {
                    over
                };
                (text, over)
            };
            let (small, large) = (of_size(MAX_BYTES / 4), of_size(MAX_BYTES));
            let (one, four) = (best(&small.0, &small.1), best(&large.0, &large.1));
            println!("{name}: {one:?}, {four:?}");
            assert!(four < one * 9, "{name}: {one:?} became {four:?}");
        }
    }

    /// Metadata at its cap, every entry of it one the floor negates.
    fn at_the_cap(item: fn(usize) -> String) -> String {
        let mut text = "[Context]\nfilesystems=".to_owned();
        for i in 0.. {
            let item = item(i);
            if text.len() + item.len() > MAX_BYTES {
                break;
            }
            text += &item;
        }
        text
    }

    /// The entries whose negations are the longest for their length: with a private folder of its
    /// own each, and the shortest there are.
    const LONGEST: [fn(usize) -> String; 3] = [
        |i| format!("~/{i:x}/a;"),
        |i| format!("{i:x};"),
        |i| format!("\\{i:x};"),
    ];

    #[test]
    fn metadata_at_its_cap_with_every_entry_negated_renders_and_reads_back() {
        for item in LONGEST {
            let app = at_the_cap(item);
            let needed = escape::negations(&app).unwrap();
            assert_eq!(needed.len(), list_items(&app).len(), "every entry");
            let over = render_for_deploy(&app, "", "").unwrap();
            assert!(over.len() <= FLOOR_GROWTH * app.len(), "{}", over.len());
            let has: BTreeSet<String> =
                read(&over).unwrap().withdrawal_args().into_iter().collect();
            assert!(needed.iter().all(|negation| has.contains(negation)));
            assert_eq!(bring_up(&app, None, &over), Ok(None));
        }
    }

    /// The largest override a deploy may leave, made of what earlier versions needed.
    #[test]
    fn an_override_at_the_deploy_cap_takes_a_whole_floor() {
        let mut full = "[Context]\nfilesystems=".to_owned();
        for i in 0.. {
            let item = format!("!~/.old{i:x};");
            if full.len() + item.len() + 1 > DEPLOY_MAX {
                break;
            }
            full += &item;
        }
        full += "\n";
        let old = read(&full).unwrap().withdrawal_args();
        // It passes the deploy itself, for an app that needs nothing.
        assert!(render_for_deploy("", "", &full).is_ok());
        for item in LONGEST {
            let app = at_the_cap(item);
            let err = render_for_deploy(&app, "", &full).unwrap_err();
            assert!(
                matches!(err, DeployError::TooLong(n) if n > DEPLOY_MAX),
                "{err}"
            );
            let up = bring_up(&app, None, &full)
                .unwrap()
                .expect("a floor to add");
            assert!(up.len() > DEPLOY_MAX);
            let has: BTreeSet<String> = read(&up).unwrap().withdrawal_args().into_iter().collect();
            for needed in escape::negations(&app).unwrap().iter().chain(&old) {
                assert!(has.contains(needed), "{needed}");
            }
            assert_eq!(bring_up(&app, None, &up), Ok(None));
        }
    }

    #[test]
    fn render_fails_on_a_text_it_cannot_read() {
        assert!(render("not a keyfile", "", &[]).is_err());
        assert!(render("", "[Context]\nnot a line\n", &[]).is_err());
    }

    #[test]
    fn an_overrides_withdrawals_are_its_negations_and_the_kept_devices() {
        let over = Context::parse(
            "[Context]\nshared=!network;ipc;\nsockets=!x11;wayland;\ndevices=!all;input;dri;kvm;\n\
             filesystems=!home;/srv;!xdg-run/x:ro;\n\n[Session Bus Policy]\na.b=none\nc.d=talk\n",
        );
        assert_eq!(
            over.withdrawal_args(),
            args(&[
                "--unshare=network",
                "--nosocket=x11",
                "--nodevice=all",
                "--device=input",
                "--device=dri",
                "--nofilesystem=home",
                "--nofilesystem=xdg-run/x",
                "--no-talk-name=a.b",
            ])
        );
        // Only a private folder the console could have written is taken over.
        let private = Context::parse("[Context]\npersistent=Games;.;.config;a/b;My Mods;\n");
        assert_eq!(
            private.withdrawal_args(),
            args(&["--persist=Games", "--persist=My Mods"])
        );
        assert!(private.keys().is_empty(), "it grants nothing");
        // Without `!all`, a device grant is no withdrawal.
        let plain = Context::parse("[Context]\ndevices=input;dri;\n");
        assert!(plain.withdrawal_args().is_empty());
    }

    #[test]
    fn entries_are_read_as_flatpak_splits_them() {
        // The path ends at the first unescaped `:`; an escaped `;` is inside the entry.
        let over = Context::parse(
            "[Context]\nfilesystems=!xdg-config/x:y:ro;!a:;!/run/a\\;b:ro;!/c\\:d:rw;\n",
        );
        assert_eq!(
            over.withdrawal_args(),
            args(&[
                "--nofilesystem=/c\\:d",
                "--nofilesystem=/run/a\\;b",
                "--nofilesystem=a",
                "--nofilesystem=xdg-config/x",
            ])
        );
    }
}
