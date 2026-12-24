//! The sandbox floor (ADR-048 A15 amendment (b), (g), (i), (n) and (o); RUY-1482, RUY-1512,
//! RUY-2219, RUY-2223): which entries of
//! a Flatpak metadata or override keyfile reach code outside the sandbox. The classes below are the
//! one source. The global override (`flatpak_global_denies`) is their finite projection: every bare
//! token Flatpak accepts ([`FLATPAK_TOKENS`]) that escapes in every mode, in the form Flatpak
//! stores it, plus the socket and talk-name denies ([`GLOBAL_DENIES`], a test holds the two
//! equal). A negation removes only the identical token, so every other spelling of an escape is
//! negated per app, from the metadata about to be deployed, by `ruya-store`, except a token
//! Flatpak refuses (`/`, bare `xdg-run`): no keyfile can grant it, so no negation is written for
//! it (RUY-1550). Pure: keyfile text in, negation arguments out.
//!
//! The classes (each spelling with its mode, a later entry never saving an earlier one):
//! - every `xdg-run` entry (bare, `xdg-run/`, any subpath), in any mode, except the baseline's
//!   exact [`RUN_KEEP`] tokens and a clean `xdg-run/app/<x>...`;
//! - every absolute path under `/run` or `/var/run` (`/var/lock` is `/run/lock`), in any mode, except an exact [`RUN_KEEP`]
//!   token, [`REMOVABLE_MEDIA`] and below in any mode, and [`RUN_DATA_RO`] and below read-only;
//!   both exceptions only for a clean spelling (no `.`, `..` or empty component) and, on a drive,
//!   down to its own folder;
//! - a path that contains one of those (`/`, `/var`), in any mode;
//! - `host`, `host-os`, `host-root` and every spelling of `home` (`~`, `~/`, `home/`), in any mode;
//! - what holds other apps' data (amendment (n)), in any mode: `~/.var` and below, `~/.local`,
//!   `~/.local/state` and `xdg-state` and below, `/home` and `/var/home` and below, and `/sysroot`
//!   and `/ostree` and below (the disk itself: `/var/home` is also
//!   `/sysroot/ostree/deploy/<os>/var/home`);
//! - what lies below a folder an app can write (amendment (o)), in any mode: below an XDG user
//!   folder, below a home folder without a dot (`~/Games/x`), below a drive
//!   (`/run/media/<user>/<label>`), below `/tmp`, `/var/tmp`, `/media`, `/mnt` and `/var/mnt`, and
//!   below `xdg-run/app/<id>`. The folders themselves stay: a grant is a root;
//! - every writable entry at `/sys` or below (amendment (o) point 7): the profile user can write
//!   its own cgroups there;
//! - the console's own folders in a home, in any mode: `ruyaos` or `ruya-*` directly under the
//!   config, data or cache folder, and below;
//! - the bare config and data folders (`xdg-config`, `~/.config`, `xdg-data`, `~/.local/share`),
//!   in any mode;
//! - every other writable entry under a home dot-path (`~/.x`, `home/.x`), `xdg-config/`,
//!   `xdg-data/` or `xdg-cache`;
//! - any entry with a `..` component, in any mode (it can lead anywhere);
//! - any entry with a `\` (Flatpak and GKeyFile unescape it: not classified, fail closed);
//! - every relative token the allow-list does not name (a token Flatpak learns later): kept are
//!   only `host-etc`, the XDG user folders (`xdg-download`, ...), home folders, and the read-only
//!   or `xdg-run/app` entries above;
//! - the session bus `sockets` the global denies;
//! - every `[Session Bus Policy]` name that talks to or owns a denied name, a wildcard
//!   (`org.freedesktop.*`) covering one included.
//!
//! Every other read-only entry stays (`xdg-config/kdeglobals:ro`). An entry inside the app's own
//! `~/.var/app/<id>` is negated like any other (amendment (n)). [`floor`] negates every escape,
//! the global override's own tokens included (what the app keeps at most, RUY-1504);
//! [`negations`], the per-app half, leaves out what the global negates with the same token, as
//! Flatpak stores it, and the tokens Flatpak refuses; [`filesystem_escapes`] and [`bus_escapes`]
//! name every escape (a positive per-app entry would beat the global one), the refused tokens
//! included (fail closed: a later Flatpak that accepts one again is still an escape here).
//!
//! Amendment (o) adds two readings of a metadata: [`private_folders`], the folders the app gets of
//! its own (`persistent=`) for the writable entries it loses, and [`nested_grants`], a kept folder
//! asked together with something below it, which the Store refuses.

use std::collections::{BTreeMap, BTreeSet};

use ruya_keyfile::{list_items, Keyfile, KeyfileError};

/// The global override's denies, as `flatpak override` options: exactly
/// `image/security-baseline.json` `flatpak_global_denies` (a test holds them equal) and the
/// image's `global-override` file (`lint-flatpak-global.ps1`). The `--nofilesystem=` entries are
/// the classifier's projection onto [`FLATPAK_TOKENS`] (amendment (i); the test
/// `global_is_the_classifiers_projection`); bare `xdg-run` and `xdg-state`, which Flatpak refuses, are no entry.
pub const GLOBAL_DENIES: [&str; 19] = [
    "--no-talk-name=org.freedesktop.Flatpak",
    "--no-talk-name=org.freedesktop.systemd1",
    "--nosocket=session-bus",
    "--nosocket=system-bus",
    "--nofilesystem=host",
    "--nofilesystem=host-os",
    "--nofilesystem=host-root",
    "--nofilesystem=home",
    "--nofilesystem=xdg-config",
    "--nofilesystem=xdg-data",
    "--nofilesystem=xdg-run/bus",
    "--nofilesystem=xdg-run/systemd",
    "--nofilesystem=/var",
    "--nofilesystem=/run",
    "--nofilesystem=/var/run",
    "--nofilesystem=/home",
    "--nofilesystem=/var/home",
    "--nofilesystem=/sysroot",
    "--nofilesystem=/ostree",
];

/// One bare `filesystems` token as Flatpak answers it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FlatpakToken {
    /// The spelling, as an app's metadata or `flatpak override --filesystem=` writes it.
    pub token: &'static str,
    /// The form `flatpak override --show` prints it in, or `None` when Flatpak refuses it.
    pub stored: Option<&'static str>,
}

/// Flatpak's bare `filesystems` tokens that escape (amendment (i)), as the Flatpak version
/// `image/security-baseline.json` `flatpak_tokens_version` answers them: exactly the baseline's
/// `flatpak_tokens` (a test holds them equal); `vm-platform-check.sh sandbox` measures each on the
/// image. Flatpak's own parser (`flatpak_context_parse_filesystem`) stores `~` as `home`, refuses
/// `/` ("use --filesystem=host for a similar result") and, as measured on 1.18.6, bare `xdg-run`
/// and `xdg-run/` ("Unknown filesystem location xdg-run"; its subpaths it accepts, RUY-1550),
/// and `xdg-state`, which it does not know at all (RUY-2219).
/// A refused token is no global deny (the global cannot hold it) and no per-app negation (no
/// keyfile can grant it), yet still an escape to the classifier.
pub const FLATPAK_TOKENS: [FlatpakToken; 21] = [
    token("host", Some("host")),
    token("host-os", Some("host-os")),
    token("host-root", Some("host-root")),
    token("home", Some("home")),
    token("~", Some("home")),
    token("xdg-config", Some("xdg-config")),
    token("xdg-data", Some("xdg-data")),
    token("xdg-run", None),
    token("xdg-run/", None),
    token("xdg-run/bus", Some("xdg-run/bus")),
    token("xdg-run/systemd", Some("xdg-run/systemd")),
    token("/", None),
    token("/var", Some("/var")),
    token("/run", Some("/run")),
    token("/var/run", Some("/var/run")),
    token("xdg-state", None),
    token("xdg-state/", None),
    token("/home", Some("/home")),
    token("/var/home", Some("/var/home")),
    token("/sysroot", Some("/sysroot")),
    token("/ostree", Some("/ostree")),
];

const fn token(token: &'static str, stored: Option<&'static str>) -> FlatpakToken {
    FlatpakToken { token, stored }
}

/// What an app keeps under the runtime folder and `/run`, each the exact token in any mode:
/// `image/security-baseline.json` `flatpak_run_keep` (a test holds them equal).
pub const RUN_KEEP: [&str; 2] = ["xdg-run/pipewire-0", "/run/udev"];

/// Console data under `/run` an app may read, never write (amendment (g)): the folder and what
/// lies below it, read-only, spelled clean. `image/security-baseline.json` `flatpak_run_data_ro`
/// (a test holds them equal).
pub const RUN_DATA_RO: [&str; 1] = ["/run/ruya-ui"];

/// The removable drives (amendment (b), architect's ruling): mounted `nosuid,nodev,noexec`, no bus
/// and no unit folder, so data: kept in both modes, spelled clean, down to a drive's own folder
/// (`/run/media/<user>/<label>`, amendment (o)).
pub const REMOVABLE_MEDIA: &str = "/run/media";

/// The mode of a `filesystems` entry.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    ReadOnly,
    ReadWrite,
    Create,
}

/// A `filesystems` entry as Flatpak reads it (`parse_filesystem_flags`): the path ends at the
/// first `:` that no `\` escapes, and the suffix after it is the mode when it is exactly `ro`,
/// `rw` or `create`; any other suffix, an empty one included, and no suffix read as read-write
/// (`xdg-config/x:y:ro` is `xdg-config/x`, read-write). The path keeps its `\` escapes, as the
/// keyfile spells it, so a negation written from it names the same entry. The one splitter of
/// the services (`ruya-store`'s `overrides.rs` cuts the mode off with it).
pub fn split_mode(entry: &str) -> (&str, Mode) {
    let mut chars = entry.char_indices();
    while let Some((i, c)) = chars.next() {
        match c {
            '\\' => {
                chars.next();
            }
            ':' => {
                let mode = match &entry[i + 1..] {
                    "ro" => Mode::ReadOnly,
                    "create" => Mode::Create,
                    _ => Mode::ReadWrite,
                };
                return (&entry[..i], mode);
            }
            _ => {}
        }
    }
    (entry, Mode::ReadWrite)
}

/// Whether the global override negates `name` with `option` (`--nofilesystem`, ...) itself.
fn global(option: &str, name: &str) -> bool {
    GLOBAL_DENIES.iter().any(|token| {
        token
            .strip_prefix(option)
            .and_then(|rest| rest.strip_prefix('='))
            == Some(name)
    })
}

/// The bus names the global override denies (`--no-talk-name=`).
fn denied_names() -> impl Iterator<Item = &'static str> {
    GLOBAL_DENIES
        .iter()
        .filter_map(|t| t.strip_prefix("--no-talk-name="))
}

/// The form Flatpak stores the `filesystems` path `path` in: a bare token's from
/// [`FLATPAK_TOKENS`] (`~` is `home`), any other path as spelled.
fn stored_form(path: &str) -> &str {
    FLATPAK_TOKENS
        .iter()
        .find(|t| t.token == path)
        .and_then(|t| t.stored)
        .unwrap_or(path)
}

/// Whether the `filesystems` path `path` (without its mode) is, exactly, a token Flatpak refuses
/// ([`FLATPAK_TOKENS`] `stored: None`): no keyfile can grant it, so no negation of it is written.
fn refused(path: &str) -> bool {
    FLATPAK_TOKENS
        .iter()
        .any(|t| t.token == path && t.stored.is_none())
}

/// Whether the per-app override leaves the negation `negation` out: the global override negates
/// what it removes with the token Flatpak stores (`--nofilesystem=~` is the global's `!home`), or
/// it names a token Flatpak refuses (a dead entry, RUY-1550).
fn left_out_per_app(negation: &str) -> bool {
    match negation.strip_prefix("--nofilesystem=") {
        Some(path) => global("--nofilesystem", stored_form(path)) || refused(path),
        None => GLOBAL_DENIES.contains(&negation),
    }
}

/// Whether the `filesystems` entry `entry` (with its mode) reaches outside the sandbox: one of the
/// classes of the module text. The global override's tokens are not looked up: they are this
/// function's projection (amendment (i)), so a test can hold the global to it.
pub fn filesystem_escapes(entry: &str) -> bool {
    let (path, mode) = split_mode(entry);
    let writable = mode != Mode::ReadOnly;
    // Flatpak unescapes `\` in the path (`/r\un/dbus` is `/run/dbus`) and GKeyFile unescapes
    // again before it: no spelling with a `\` is classified, every one is negated (fail closed).
    if path.contains('\\') {
        return true;
    }
    let raw: Vec<&str> = path.split('/').collect();
    if raw.contains(&"..") {
        return true;
    }
    let absolute = path.starts_with('/');
    // No `.` and no empty component; the empty one before an absolute path's first `/` is the root.
    let clean = raw
        .iter()
        .enumerate()
        .all(|(i, c)| (i == 0 && absolute) || !(c.is_empty() || *c == "."));
    let parts = components(path);
    if RUN_KEEP.contains(&path) {
        return false;
    }
    if below_a_writable_folder(&parts, absolute) {
        return true;
    }
    if absolute {
        absolute_escapes(&parts, clean, writable)
    } else {
        relative_escapes(&parts, clean, writable)
    }
}

/// The components of a `filesystems` path without the empty and `.` ones.
fn components(path: &str) -> Vec<&str> {
    path.split('/')
        .filter(|c| !c.is_empty() && *c != ".")
        .collect()
}

/// Whether the path lies below a folder an app can write (amendment (o) point 1): Flatpak mounts
/// where the path leads, so a grant is only ever such a folder itself, whose parent no app can
/// write. `parts`: the path's components without the empty and `.` ones.
fn below_a_writable_folder(parts: &[&str], absolute: bool) -> bool {
    if absolute {
        return match parts {
            ["run", "media", rest @ ..] | ["var", "run", "media", rest @ ..] => rest.len() > 2,
            ["tmp" | "media" | "mnt", _, ..] | ["var", "tmp" | "mnt", _, ..] => true,
            _ => false,
        };
    }
    match parts {
        ["home" | "~", folder, _, ..] => !folder.starts_with('.'),
        ["xdg-run", "app", _, _, ..] => true,
        [dir, _, ..] => user_dir(dir).is_some(),
        _ => false,
    }
}

/// `parts`: the path's components without the empty and `.` ones.
fn absolute_escapes(parts: &[&str], clean: bool, writable: bool) -> bool {
    let run = match parts {
        ["run", rest @ ..] | ["var", "run", rest @ ..] => Some(rest),
        _ => None,
    };
    if let Some(rest) = run {
        if clean && below(rest, REMOVABLE_MEDIA) {
            return false;
        }
        if clean && !writable && RUN_DATA_RO.iter().any(|root| below(rest, root)) {
            return false;
        }
        return true;
    }
    match parts {
        // `/` and `/var` contain `/run` (`/var/run`).
        [] | ["var"] => true,
        // `/run/lock`, by its link in `/var`.
        ["var", "lock", ..] => true,
        // Every home, and the disk they lie on (`/ostree` is a link to `/sysroot/ostree`).
        ["home", ..] | ["var", "home", ..] | ["sysroot", ..] | ["ostree", ..] => true,
        // The kernel's settings: the profile user can write its own cgroups there.
        ["sys", ..] => writable,
        _ => false,
    }
}

/// Whether the components under `/run` (`rest`) are `root` (`/run/<x>`) or lie below it.
fn below(rest: &[&str], root: &str) -> bool {
    let root: Vec<&str> = root
        .strip_prefix("/run/")
        .unwrap_or(root)
        .split('/')
        .collect();
    rest.starts_with(&root)
}

/// The XDG user folders (`xdg-download`, ...), kept in any mode, nothing below them (amendment
/// (o)), each with its English default name in the home (xdg-user-dirs' `user-dirs.defaults`), the
/// name of the app's private folder: Flatpak's `get_xdg_user_dir_from_string` names minus the base
/// directories (`xdg-config`, `xdg-data`, `xdg-cache`, `xdg-state`, `xdg-run`), which have arms
/// of their own.
const USER_DIRS: [(&str, &str); 8] = [
    ("xdg-desktop", "Desktop"),
    ("xdg-documents", "Documents"),
    ("xdg-download", "Downloads"),
    ("xdg-music", "Music"),
    ("xdg-pictures", "Pictures"),
    ("xdg-public-share", "Public"),
    ("xdg-templates", "Templates"),
    ("xdg-videos", "Videos"),
];

/// The default name in the home of the XDG user folder `token` ([`USER_DIRS`]).
fn user_dir(token: &str) -> Option<&'static str> {
    USER_DIRS
        .iter()
        .find(|(t, _)| *t == token)
        .map(|(_, name)| *name)
}

/// `parts`: the path's components without the empty and `.` ones. An allow-list: a relative token
/// stays only when amendment (b) keeps it; `host`, `host-os`, `host-root` and every token not
/// named here (one Flatpak may learn later included) are escapes.
fn relative_escapes(parts: &[&str], clean: bool, writable: bool) -> bool {
    match parts {
        // A spelling of `home`, in every mode.
        ["home" | "~"] => true,
        ["home" | "~", rest @ ..] => home_path_escapes(rest, writable),
        ["xdg-run", "app", _, ..] => !clean,
        ["xdg-run", ..] => true,
        ["xdg-config" | "xdg-data", rest @ ..] => {
            rest.is_empty() || base_folder_escapes(rest, writable)
        }
        ["xdg-cache", rest @ ..] => base_folder_escapes(rest, writable),
        ["xdg-state", ..] => true,
        [dir] if user_dir(dir).is_some() => false,
        // The host's /etc (at /run/host/etc), kept as the absolute `/etc` is.
        ["host-etc"] => false,
        _ => true,
    }
}

/// `rest`: the path's components below the home folder (amendment (n)). `~/.config`,
/// `~/.local/share` and `~/.cache` are the other spellings of `xdg-config`, `xdg-data` and
/// `xdg-cache`.
fn home_path_escapes(rest: &[&str], writable: bool) -> bool {
    match rest {
        // Every app's data, and the older versions the save manager keeps.
        [".var", ..] | [".local"] | [".local", "state", ..] => true,
        [".config"] | [".local", "share"] => true,
        [".config", below @ ..] | [".local", "share", below @ ..] | [".cache", below @ ..] => {
            base_folder_escapes(below, writable)
        }
        [first, ..] => writable && first.starts_with('.'),
        [] => true,
    }
}

/// The console's own folders in a home (amendment (n)): this one and every one that starts with
/// [`CONSOLE_PREFIX`].
const CONSOLE_FOLDER: &str = "ruyaos";
const CONSOLE_PREFIX: &str = "ruya-"; // ids-ok: a folder of the console's in a home, no user name

/// `below`: the components below a home's config, data or cache folder. Writable, all of it is an
/// escape; read-only, only the console's own folders are (`ruyaos`, `ruya-*`).
fn base_folder_escapes(below: &[&str], writable: bool) -> bool {
    writable
        || below
            .first()
            .is_some_and(|name| *name == CONSOLE_FOLDER || name.starts_with(CONSOLE_PREFIX))
}

/// Whether `[Session Bus Policy] name=policy` reaches a name the global override denies: talk or
/// own (any policy but `see` and `none`) of a denied name or of a wildcard covering one.
pub fn bus_escapes(name: &str, policy: &str) -> bool {
    if matches!(policy, "see" | "none") {
        return false;
    }
    denied_names().any(|denied| covers(name, denied))
}

/// Whether the bus policy key `pattern` (a name, `prefix.*` or `*`) applies to `name`.
fn covers(pattern: &str, name: &str) -> bool {
    if pattern == name || pattern == "*" {
        return true;
    }
    pattern.strip_suffix(".*").is_some_and(|prefix| {
        name == prefix
            || name
                .strip_prefix(prefix)
                .is_some_and(|rest| rest.starts_with('.'))
    })
}

/// Whether the `sockets` entry `name` reaches outside the sandbox (the unfiltered buses the global
/// override denies).
pub fn socket_escapes(name: &str) -> bool {
    global("--nosocket", name)
}

/// The granted entries of a keyfile list value (`a;!b;c;`), as Flatpak has them (a blank is a part
/// of its entry): `!` ones and empty ones left out.
fn granted(value: Option<&str>) -> impl Iterator<Item = &str> {
    list_items(value.unwrap_or(""))
        .into_iter()
        .filter(|e| !e.starts_with('!'))
}

/// The granted `filesystems` entries of a keyfile.
fn granted_files(file: &Keyfile) -> Vec<&str> {
    file.group("Context")
        .map(|context| granted(context.get("filesystems")).collect())
        .unwrap_or_default()
}

/// Where a `filesystems` path leads, one spelling for each place, so two entries can be compared:
/// `~/x` and `home/x` are `home`, `x`; a user folder is its default name in the home; `/var/run`
/// is `/run`, and `/media` and `/mnt` are what the image links them to (`/run/media`,
/// `/var/mnt`). `None` for a path with `..` or `\`, which is not read (it is an escape as it is).
fn place(path: &str) -> Option<Vec<&str>> {
    let raw = components(path);
    if path.contains('\\') || raw.contains(&"..") {
        return None;
    }
    let (head, rest): (Vec<&str>, &[&str]) = match raw.as_slice() {
        ["var", "run", rest @ ..] if path.starts_with('/') => (vec!["/", "run"], rest),
        ["media", rest @ ..] if path.starts_with('/') => (vec!["/", "run", "media"], rest),
        ["mnt", rest @ ..] if path.starts_with('/') => (vec!["/", "var", "mnt"], rest),
        rest if path.starts_with('/') => (vec!["/"], rest),
        ["home" | "~", rest @ ..] => (vec!["home"], rest),
        [dir, rest @ ..] => match user_dir(dir) {
            Some(name) => (vec!["home", name], rest),
            None => (vec![*dir], rest),
        },
        [] => return None,
    };
    Some(head.into_iter().chain(rest.iter().copied()).collect())
}

/// Whether the `filesystems` path `path` is one amendment (o) point 1 withdraws.
fn is_nested(path: &str) -> bool {
    let parts = components(path);
    !path.contains('\\')
        && !parts.contains(&"..")
        && below_a_writable_folder(&parts, path.starts_with('/'))
}

/// The folders an app keeps a grant on, by the place each leads to ([`place`], its parts joined
/// with `/`), so what lies below one is found by its path alone, however many entries there are.
pub struct KeptGrants<'a>(BTreeMap<String, &'a str>);

impl<'a> KeptGrants<'a> {
    /// Of the granted `filesystems` entries `entries`; the first spelling of a place counts.
    fn of_entries(entries: &[&'a str]) -> Self {
        let mut kept = BTreeMap::new();
        for entry in entries.iter().filter(|entry| !filesystem_escapes(entry)) {
            if let Some(place) = place(split_mode(entry).0) {
                kept.entry(place.join("/")).or_insert(*entry);
            }
        }
        KeptGrants(kept)
    }

    /// Of a parsed metadata file.
    pub fn of(metadata: &'a Keyfile) -> Self {
        Self::of_entries(&granted_files(metadata))
    }

    /// The kept entry that the `filesystems` path `path`, one amendment (o) point 1 withdraws, lies
    /// below (the outermost one): its negation would lay an empty folder into that one. `None` for
    /// a path point 1 does not withdraw, and for one below no kept folder.
    pub fn above(&self, path: &str) -> Option<&'a str> {
        if self.0.is_empty() || !is_nested(path) {
            return None;
        }
        let inner = place(path)?.join("/");
        inner
            .match_indices('/')
            .find_map(|(end, _)| self.0.get(&inner[..end]).copied())
    }
}

/// A folder the app keeps and an entry below it that amendment (o) point 1 withdraws, both as the
/// metadata spells them (point 6): Flatpak would lay an empty folder over the inner path and lose
/// what the app writes there, so the Store does not deploy such an app. `None`: it asks for no
/// such pair.
pub fn nested_grants(metadata: &str) -> Result<Option<(String, String)>, KeyfileError> {
    let file = Keyfile::parse_lenient(metadata)?;
    let entries = granted_files(&file);
    let kept = KeptGrants::of_entries(&entries);
    Ok(entries.iter().find_map(|inner| {
        kept.above(split_mode(inner).0)
            .map(|outer| (outer.to_owned(), (*inner).to_owned()))
    }))
}

/// Whether `name` can be a private folder's (amendment (o) point 3): one plain name in the home.
/// Not one that starts with a blank: as the first of the list, a keyfile would lose it.
pub fn is_private_folder(name: &str) -> bool {
    !name.is_empty()
        && !name.starts_with(|c: char| c == '.' || c.is_ascii_whitespace())
        && !name.contains(['/', '\\', ';'])
}

/// The home folder `path` is (`~/Games`, `xdg-documents`), or the one it lies in.
fn home_folder(path: &str) -> Option<&str> {
    match place(path)?.as_slice() {
        ["home", folder, ..] => Some(*folder),
        _ => None,
    }
}

/// The folders of the home the app of `metadata` keeps a grant on, in any mode (amendment (o)
/// point 3): none of them is private to it.
pub fn kept_folders(metadata: &str) -> Result<BTreeSet<String>, KeyfileError> {
    let file = Keyfile::parse_lenient(metadata)?;
    Ok(granted_files(&file)
        .into_iter()
        .filter(|entry| !filesystem_escapes(entry))
        .filter_map(|entry| home_folder(split_mode(entry).0))
        .filter(|folder| is_private_folder(folder))
        .map(str::to_owned)
        .collect())
}

/// The folders the app of `metadata` gets of its own (`persistent=`, amendment (o) point 3): the
/// first folder of every writable entry below a home folder or a user folder that point 1
/// withdraws, except one it keeps a grant on. The first folder, not the entry's own path: Flatpak
/// mounts nothing there, without an error, when the parent does not exist on the host.
pub fn private_folders(metadata: &str) -> Result<BTreeSet<String>, KeyfileError> {
    let file = Keyfile::parse_lenient(metadata)?;
    let kept = kept_folders(metadata)?;
    Ok(granted_files(&file)
        .into_iter()
        .map(split_mode)
        .filter(|(path, mode)| *mode != Mode::ReadOnly && is_nested(path))
        .filter_map(|(path, _)| home_folder(path))
        .filter(|folder| is_private_folder(folder) && !kept.contains(*folder))
        .map(str::to_owned)
        .collect())
}

/// The sandbox floor of a metadata or override keyfile: one `flatpak override` negation for every
/// granted entry that escapes, the global override's own tokens included, sorted, each once
/// (`--nofilesystem=<path>` without the mode, `--nosocket=<name>`, `--no-talk-name=<name>`). What
/// the app keeps at most once the global override and its own per-app floor ([`negations`]) are on
/// top of it: `ruya-store` reads the console's withdrawals (`GetPermissions` `console`) from it. A
/// text the keyfile reader cannot read is an error: the caller fails rather than guess the floor.
pub fn floor(keyfile: &str) -> Result<Vec<String>, KeyfileError> {
    Ok(floor_in(&Keyfile::parse_lenient(keyfile)?))
}

/// The [`floor`] of a parsed file: an override has a cap of its own, so its reader parses it.
pub fn floor_in(file: &Keyfile) -> Vec<String> {
    let mut out = BTreeSet::new();
    if let Some(context) = file.group("Context") {
        for entry in granted(context.get("filesystems")) {
            if filesystem_escapes(entry) {
                out.insert(format!("--nofilesystem={}", split_mode(entry).0));
            }
        }
        for name in granted(context.get("sockets")) {
            if socket_escapes(name) {
                out.insert(format!("--nosocket={name}"));
            }
        }
    }
    if let Some(bus) = file.group("Session Bus Policy") {
        for name in bus.keys() {
            if bus_escapes(name, bus.get(name).unwrap_or("")) {
                out.insert(format!("--no-talk-name={name}"));
            }
        }
    }
    out.into_iter().collect()
}

/// The per-app floor of a metadata or override keyfile: the [`floor`] minus what the global
/// override already negates with the token Flatpak stores ([`GLOBAL_DENIES`]; `~` is the global's
/// `home`) and minus the exact tokens Flatpak refuses (`/`, `xdg-run`, `xdg-run/`: it drops them
/// from a keyfile, so a negation of one is dead), the negations the console writes into the app's
/// own override. Only the exact token is left out: `//` or `xdg-run/x` stay. A text the keyfile
/// reader cannot read is an error: the caller fails rather than deploy an app whose floor it does
/// not know.
pub fn negations(keyfile: &str) -> Result<Vec<String>, KeyfileError> {
    Ok(negations_in(&Keyfile::parse_lenient(keyfile)?))
}

/// The [`negations`] of a parsed file ([`floor_in`]).
pub fn negations_in(file: &Keyfile) -> Vec<String> {
    floor_in(file)
        .into_iter()
        .filter(|negation| !left_out_per_app(negation))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The per-app negations of one `filesystems` entry.
    fn floor_of(entry: &str) -> Vec<String> {
        negations(&format!("[Context]\nfilesystems={entry};\n")).unwrap()
    }

    fn negated(entry: &str) {
        let path = split_mode(entry).0;
        assert_eq!(
            floor_of(entry),
            vec![format!("--nofilesystem={path}")],
            "{entry} is negated"
        );
    }

    fn kept(entry: &str) {
        assert!(floor_of(entry).is_empty(), "{entry} is kept");
        assert!(!filesystem_escapes(entry), "{entry} is no escape");
    }

    /// An escape the global override negates itself (amendment (i)): in the floor, never in the
    /// app's own override.
    fn global_token(entry: &str) {
        let path = split_mode(entry).0;
        assert!(filesystem_escapes(entry), "{entry} is an escape");
        assert_eq!(
            floor(&format!("[Context]\nfilesystems={entry};\n")).unwrap(),
            vec![format!("--nofilesystem={path}")],
            "{entry} is in the floor"
        );
        assert!(floor_of(entry).is_empty(), "{entry}: the global negates it");
    }

    /// An escape spelled as a token Flatpak refuses (FLATPAK_TOKENS `stored: None`, RUY-1550):
    /// still an escape and in the floor (fail closed), yet no per-app negation (a dead entry) and
    /// no global deny (the global cannot hold it).
    fn refused_token(entry: &str) {
        let path = split_mode(entry).0;
        assert!(filesystem_escapes(entry), "{entry} is an escape");
        assert_eq!(
            floor(&format!("[Context]\nfilesystems={entry};\n")).unwrap(),
            vec![format!("--nofilesystem={path}")],
            "{entry} is in the floor"
        );
        assert!(
            floor_of(entry).is_empty(),
            "{entry}: Flatpak refuses it, no per-app negation"
        );
        assert!(
            !GLOBAL_DENIES.contains(&format!("--nofilesystem={path}").as_str()),
            "{entry}: no global deny"
        );
    }

    #[test]
    fn the_path_ends_at_the_first_unescaped_colon() {
        assert_eq!(
            split_mode("xdg-download:ro"),
            ("xdg-download", Mode::ReadOnly)
        );
        assert_eq!(split_mode("/run/media:rw"), ("/run/media", Mode::ReadWrite));
        assert_eq!(split_mode("~/x:create"), ("~/x", Mode::Create));
        assert_eq!(split_mode("home"), ("home", Mode::ReadWrite));
        // Flatpak's reading: the first `:` ends the path; a suffix that is not exactly a mode,
        // an empty one included, is read-write.
        assert_eq!(split_mode("a:x:ro"), ("a", Mode::ReadWrite));
        assert_eq!(split_mode("a:"), ("a", Mode::ReadWrite));
        assert_eq!(split_mode("a:rw:ro"), ("a", Mode::ReadWrite));
        assert_eq!(split_mode("/run/x:bogus"), ("/run/x", Mode::ReadWrite));
        // An escaped `:` is part of the path.
        assert_eq!(split_mode("/a\\:b:ro"), ("/a\\:b", Mode::ReadOnly));
        // So a mode hidden behind a second suffix is no mode: these are writable escapes.
        negated("xdg-config/systemd:x:ro");
        negated("~/.config:x:ro");
        negated("/run/ruya-ui:rw:ro");
    }

    #[test]
    fn an_entry_with_a_backslash_is_an_escape() {
        for entry in [
            "/r\\un/dbus",
            "/r\\un/dbus:ro",
            "xdg-\\run/bus",
            "xdg-download/x\\:y",
            "/opt/a\\\\b:ro",
            "/run/dbus\\s",
        ] {
            negated(entry);
        }
    }

    #[test]
    fn a_list_splits_where_gkeyfile_splits_it() {
        assert_eq!(list_items("a;!b;;c;"), vec!["a", "!b", "c"]);
        // An escaped `;` is inside the item; an escaped `\` before a `;` is not.
        assert_eq!(list_items("/run/a\\;b;c"), vec!["/run/a\\;b", "c"]);
        assert_eq!(list_items("a\\\\;b"), vec!["a\\\\", "b"]);
        assert_eq!(
            floor_of("/run/a\\;xdg-download"),
            vec!["--nofilesystem=/run/a\\;xdg-download"]
        );
        assert!(list_items("").is_empty());
    }

    /// A blank is a part of its entry, so the negation names the entry Flatpak has, and a mode
    /// counts only when it is exact.
    #[test]
    fn blanks_belong_to_the_entry_and_to_its_mode() {
        for (value, want) in [
            ("~/X/x ;", "~/X/x "),
            ("~/X/x\t;", "~/X/x\t"),
            ("~/X/x\u{a0};", "~/X/x\u{a0}"),
            ("~/X/x\u{3000};", "~/X/x\u{3000}"),
            ("~/X/x ", "~/X/x "),
            ("xdg-music; ~/X/x;", " ~/X/x"),
            ("\u{a0}~/X/x;", "\u{a0}~/X/x"),
            ("xdg-run/app/a.b.C/x ;", "xdg-run/app/a.b.C/x "),
            ("~/X/x\\s;", "~/X/x\\s"),
            ("~/.config/x:ro ;", "~/.config/x"),
            ("~/.config/x:ro\t;", "~/.config/x"),
            ("~/.config/x:ro\u{a0};", "~/.config/x"),
            ("~/.config/x: ro;", "~/.config/x"),
            ("~/.config/x:ro ", "~/.config/x"),
            // What the keyfile skips before a value is no part of it.
            (" \t~/X/x;", "~/X/x"),
        ] {
            let floor = negations(&files(value)).unwrap();
            assert_eq!(floor, vec![format!("--nofilesystem={want}")], "{value:?}");
            // Read back from an override, it is no grant.
            let back = files(&format!("!{want};"));
            assert!(negations(&back).unwrap().is_empty(), "{value:?}");
        }
        assert!(negations(&files("~/.config/x:ro;")).unwrap().is_empty());
        let private = |value: &str| private_folders(&files(value)).unwrap();
        assert_eq!(private("~/X/x ;"), BTreeSet::from(["X".to_owned()]));
        assert_eq!(private("~/X /x;"), BTreeSet::from(["X ".to_owned()]));
        assert!(private("~/ X/x;").is_empty());
        assert!(bus_escapes("org.freedesktop.Flatpak", "none "));
    }

    #[test]
    fn an_unknown_relative_token_is_an_escape() {
        // host-root (the whole host at /run/host/root) is the global's since amendment (i).
        global_token("host-root");
        global_token("host-root:ro");
        for entry in [
            "host-root/",
            "host-etc/x",
            "xdg-foo",
            "xdg-downloads",
            "~x",
            "games",
            "host-reset",
        ] {
            negated(entry);
        }
        for entry in [
            "host-etc",
            "host-etc:ro",
            "xdg-desktop",
            "xdg-pictures:ro",
            "xdg-public-share",
            "xdg-templates:create",
            "xdg-videos",
            "~/Games:rw",
        ] {
            kept(entry);
        }
    }

    #[test]
    fn the_architects_list() {
        kept("/run/media");
        kept("/run/media/x:ro");
        kept("/run/ruya-ui:ro");
        for entry in [
            "/run/media/../dbus",
            "/run/media/./x",
            "/run//dbus",
            "/var/run/dbus",
            "/run/mediax",
            "/run/user/1000",
            "/run/ruya-ui:rw",
        ] {
            negated(entry);
        }
    }

    #[test]
    fn under_run_only_the_keep_tokens_and_the_clean_data_folders_stay() {
        for entry in [
            "/run/media:rw",
            "/run/media/usb:create",
            "/var/run/media",
            "/run/ruya-ui/p1/now:ro",
            "/var/run/ruya-ui:ro",
            "/run/udev",
            "/run/udev:ro",
            "xdg-run/pipewire-0",
            "xdg-run/pipewire-0:ro",
            "xdg-run/app/com.example.Other",
        ] {
            kept(entry);
        }
        // The bare tokens are the global's since amendment (i); their other spellings are per app.
        for entry in ["/run", "/run:ro", "/var/run", "/var/run:create"] {
            global_token(entry);
        }
        // Flatpak 1.18.6 refuses bare `xdg-run` and `xdg-run/` (RUY-1550): escapes, no negation.
        for entry in ["xdg-run", "xdg-run:ro", "xdg-run/", "xdg-run/:create"] {
            refused_token(entry);
        }
        for entry in [
            "/run/",
            "/var/run/",
            "/run/dbus/system_bus_socket:ro",
            "/var/lock",
            "/var/lock:ro",
            "/var/lock/x:ro",
            "/var//lock/x:create",
            "/run/user/1000/bus",
            "/run/flatpak",
            "/run/host",
            "/run/media/",
            "/run/media//x",
            "//run/media",
            "/run/ruya-ui",
            "/run/ruya-ui/p1:create",
            "/run/ruya-ui/./p1:ro",
            "/run/ruya-uix:ro",
            // The keep tokens are exact: no other spelling, no subpath.
            "/run/udev/",
            "/run/udev/control",
            "/var/run/udev",
            "/run//udev",
            "xdg-run/pipewire-0/",
            "xdg-run/pipewire-0-manager",
            "xdg-run//",
            "xdg-run/./",
            "xdg-run/app",
            "xdg-run/app/",
            "xdg-run/app//x",
            "xdg-run/app/./x",
            "xdg-run/dbus-1:ro",
            "xdg-run/gvfs",
            "xdg-run/systemd/private",
            "xdg-run/bus/",
        ] {
            negated(entry);
        }
    }

    #[test]
    fn a_path_containing_run_or_a_home_is_an_escape() {
        // Flatpak refuses `/` (FLATPAK_TOKENS): neither the global nor the app's override can
        // hold it (RUY-1550); every other spelling of it is negated per app.
        refused_token("/");
        refused_token("/:ro");
        for entry in ["//", "/./var", "/var/", "/./"] {
            negated(entry);
        }
        for entry in ["/var", "/var:ro", "/var:rw", "/home", "/var/home"] {
            global_token(entry);
        }
        for entry in [
            "/var/home/ruya-p1",
            "/home/ruya-p1/.config",
            "/var/home/ruya-p1/Games:create",
        ] {
            negated(entry);
        }
        for entry in [
            "/varx",
            "/homes:ro",
            "/sysrootx:ro",
            "/var/lib/games",
            "/opt/thing",
            "/media",
            "/usr/share/fonts:ro",
            "/var/runx",
        ] {
            kept(entry);
        }
    }

    #[test]
    fn spellings_of_home_and_the_home_dot_paths() {
        // Flatpak stores `~` as `home` (FLATPAK_TOKENS): the global's `!home` negates it.
        global_token("~");
        global_token("~:ro");
        for entry in ["~/", "home/", "home/:ro", "~/.config", "home/.local/share"] {
            negated(entry);
        }
        negated("~/.var/app/x:create");
        for entry in [
            "~/.config/MangoHud:ro",
            "~/Games",
            "home/Games:rw",
            "xdg-download",
        ] {
            kept(entry);
        }
    }

    #[test]
    fn the_xdg_folders() {
        for entry in [
            "xdg-config/",
            "xdg-config/:ro",
            "xdg-data/:ro",
            "xdg-config/systemd",
            "xdg-config/x:create",
            "xdg-data/dbus-1/services",
            "xdg-cache",
            "xdg-cache/x",
            "xdg-state/x",
        ] {
            negated(entry);
        }
        for entry in [
            "xdg-config/MangoHud:ro",
            "xdg-data/Steam:ro",
            "xdg-cache:ro",
            "xdg-download",
            "xdg-music:ro",
            "xdg-documents",
            "host-etc",
        ] {
            kept(entry);
        }
    }

    /// Amendment (n): what holds other apps' data or the console's is withdrawn read-only too, in
    /// every spelling and mode.
    #[test]
    fn no_mode_and_no_spelling_reaches_another_apps_data() {
        for path in [
            "~/.var",
            "~/.var/",
            "~//.var",
            "~/./.var/app",
            "home/.var",
            "home/.var/app",
            "~/.var/app/com.valvesoftware.Steam",
            "~/.var/app/com.valvesoftware.Steam/data/Steam",
            "~/.local",
            "home/.local/",
            "~/.local/state",
            "home/.local/state/x",
            "~/.local/./state/ruyaos",
            "xdg-state/x",
            "xdg-state/ruyaos/saves",
            "~/.config",
            "home/.config/",
            "~/.local/share",
            "home/.local/share/",
            "~/.config/ruyaos",
            "xdg-config/ruyaos",
            "xdg-config/./ruya-shell/x",
            "~/.local/share/ruya-saves",
            "xdg-data/ruyaos/x",
            "~/.cache/ruya-art",
            "xdg-cache/ruyaos",
            "/home/",
            "//home",
            "/home/ruya-p1",
            "/var/home/",
            "/var//home/ruya-p1/.var/app",
            "/sysroot/",
            "/sysroot/ostree/deploy/default/var/home/ruya-p1",
            "/ostree/deploy",
        ] {
            for mode in ["", ":ro", ":rw", ":create"] {
                negated(&format!("{path}{mode}"));
            }
        }
        for path in ["/home", "/var/home", "/sysroot", "/ostree"] {
            for mode in ["", ":ro", ":rw", ":create"] {
                global_token(&format!("{path}{mode}"));
            }
        }
        for path in ["xdg-state", "xdg-state/"] {
            for mode in ["", ":ro", ":rw", ":create"] {
                refused_token(&format!("{path}{mode}"));
            }
        }
    }

    #[test]
    fn the_other_read_only_home_entries_stay() {
        for path in [
            "xdg-config/kdeglobals",
            "~/.config/kdeglobals",
            "xdg-config/gtk-4.0",
            "xdg-config/ruya",
            "xdg-config/x/ruyaos",
            "~/.local/share/fonts",
            "xdg-data/themes",
            "~/.local/bin",
            "~/.cache",
            "xdg-cache/fontconfig",
            "~/.ssh",
            "~/.varx",
            "~/.themes",
        ] {
            kept(&format!("{path}:ro"));
            negated(path);
        }
        // Outside the dot-paths a name of the console's is no console folder.
        kept("~/ruyaos");
    }

    /// Amendment (o) point 1: each folder an app can write is kept as a root and nothing below it
    /// is, in every mode and spelling.
    #[test]
    fn a_grant_is_a_root_never_a_path_below_one() {
        let modes = ["", ":ro", ":rw", ":create"];
        let user_folders = USER_DIRS.iter().map(|(token, _)| (*token).to_owned());
        let roots = user_folders.chain(
            [
                "~/Games",
                "home/Games",
                "~//Games/",
                "~/./Games",
                "/run/media",
                "/run/media/p1",
                "/run/media/p1/DISK",
                "/var/run/media/p1/DISK",
                "/tmp",
                "/tmp/",
                "//tmp",
                "/var/tmp",
                "/media",
                "/mnt",
                "/var/mnt",
                "/var/./mnt",
                "xdg-run/app/com.example.Other",
            ]
            .map(str::to_owned),
        );
        let mut seen = 0;
        for root in roots {
            for mode in modes {
                kept(&format!("{root}{mode}"));
                // `/run/media` and `/run/media/<user>` are roots too: only a drive's own folder
                // has something an app can write above what lies below it.
                if root.contains("/run/media") && !root.ends_with("/DISK") {
                    continue;
                }
                for below in ["x", "x/y/z", ".x", "/x", "./x", "x/"] {
                    negated(&format!("{root}/{below}{mode}"));
                    seen += 1;
                }
            }
        }
        assert_eq!(seen, (8 + 17 - 2) * 4 * 6);
    }

    /// Amendment (o) point 1 leaves the folders no app can write below alone.
    #[test]
    fn what_no_app_can_write_keeps_its_subfolders() {
        for entry in [
            "xdg-config/kdeglobals:ro",
            "~/.themes/x:ro",
            "/run/ruya-ui/p1:ro",
            "/usr/share/fonts:ro",
            "/var/lib/games/x",
            "/opt/tmp/x",
        ] {
            kept(entry);
        }
    }

    /// Amendment (o) point 7. `/sysroot` is another folder, an escape in every mode.
    #[test]
    fn a_writable_entry_at_sys_or_below_is_an_escape() {
        for path in [
            "/sys",
            "/sys/",
            "//sys",
            "/./sys",
            "/sys/fs",
            "/sys/fs/cgroup",
            "/sys/fs//cgroup",
            "/sys/fs/cgroup/user.slice/x",
            "/sys/devices",
        ] {
            kept(&format!("{path}:ro"));
            for mode in ["", ":rw", ":create"] {
                negated(&format!("{path}{mode}"));
            }
        }
        for mode in ["", ":ro", ":rw", ":create"] {
            assert!(filesystem_escapes(&format!("/sysroot{mode}")), "{mode}");
        }
        kept("/system");
    }

    fn files(entries: &str) -> String {
        format!("[Context]\nfilesystems={entries}\n")
    }

    /// Amendment (o) point 3.
    #[test]
    fn a_withdrawn_writable_entry_gives_the_app_its_first_folder() {
        let private = |entries: &str| -> Vec<String> {
            private_folders(&files(entries))
                .unwrap()
                .into_iter()
                .collect()
        };
        for (entries, want) in [
            ("~/Games/Heroic;", vec!["Games"]),
            ("home/Games/a/b:create;~/Games/c;", vec!["Games"]),
            ("~//My Games/./x:rw;", vec!["My Games"]),
            // Both spellings of a user folder are one.
            ("xdg-documents/x;~/Documents/y;", vec!["Documents"]),
            (
                "xdg-desktop/x;xdg-download/x;xdg-music/x;xdg-pictures/x;xdg-public-share/x;\
                 xdg-templates/x;xdg-videos/x;",
                vec![
                    "Desktop",
                    "Downloads",
                    "Music",
                    "Pictures",
                    "Public",
                    "Templates",
                    "Videos",
                ],
            ),
            // Read-only entries get none, and neither does what is not below a home folder.
            ("~/Games/x:ro;xdg-music/x:ro;", vec![]),
            ("/tmp/x;/run/media/a/b/c;xdg-run/app/a.b/c;/mnt/x;", vec![]),
            ("~/.config/x;xdg-data/x;~/.var/app/a.b/c;", vec![]),
            ("~/Games;xdg-documents;home;", vec![]),
            ("~/Ga\\\\mes/x;~/../x/y;~/a/../b;", vec![]),
            ("!~/Games/x;", vec![]),
            // A kept grant wins, in any mode and spelling.
            ("~/Games/x;~/Games:ro;~/Mods/y;", vec!["Mods"]),
            ("xdg-documents/x;home/Documents;", vec![]),
            ("~/Downloads/x;xdg-download:ro;", vec![]),
        ] {
            assert_eq!(private(entries), want, "{entries}");
        }
        assert_eq!(
            kept_folders(&files("~/Games:ro;xdg-music;~/Mods/x;/tmp;~/.x:ro;home;")).unwrap(),
            BTreeSet::from(["Games".to_owned(), "Music".to_owned()])
        );
        for name in ["", ".", "..", ".config", "a/b", "a\\b", "a;b"] {
            assert!(!is_private_folder(name), "{name:?}");
        }
        assert!(is_private_folder("Games") && is_private_folder("My Games"));
        assert!(private_folders("no keyfile").is_err());
    }

    /// Amendment (o) point 6.
    #[test]
    fn a_folder_and_something_below_it_are_found_in_any_mode_and_spelling() {
        for (outer, inner) in [
            ("~/Root", "~/Root/sub"),
            ("home/Root", "~//Root/./sub/x"),
            ("xdg-documents", "~/Documents/x"),
            ("~/Downloads", "xdg-download/x"),
            ("/run/media", "/run/media/p1/DISK/x"),
            ("/run/media/p1/DISK", "/var/run/media/p1/DISK/x/y"),
            ("/run/media", "/media/p1"),
            ("/var/mnt", "/mnt/x"),
            ("/tmp", "/tmp/x"),
            ("/var/tmp", "/var/tmp/x"),
            ("xdg-run/app/a.b", "xdg-run/app/a.b/c"),
        ] {
            for outer_mode in ["", ":ro", ":create"] {
                for inner_mode in ["", ":ro", ":create"] {
                    let (outer, inner) = (
                        format!("{outer}{outer_mode}"),
                        format!("{inner}{inner_mode}"),
                    );
                    for text in [format!("{outer};{inner};"), format!("{inner};x;{outer};")] {
                        assert_eq!(
                            nested_grants(&files(&text)).unwrap(),
                            Some((outer.clone(), inner.clone())),
                            "{text}"
                        );
                    }
                }
            }
        }
        for entries in [
            "~/Root/a;~/Root/b;",
            "~/Root;~/Rooted/sub;",
            "~/Root;xdg-music;/tmp;/run/media;/run/media/p1/DISK;",
            "~/Root;!~/Root/sub;",
            "!~/Root;~/Root/sub;",
            // A folder the floor takes is none the app keeps.
            "home;~/Root/sub;",
            "xdg-config;~/.config/x:ro;",
            // Below a folder no app can write: point 1 withdraws nothing there.
            "/run/ruya-ui:ro;/run/ruya-ui/x:ro;",
            "",
        ] {
            assert_eq!(nested_grants(&files(entries)).unwrap(), None, "{entries}");
        }
        assert!(nested_grants("no keyfile").is_err());
        let whole = files("~/Games;");
        let whole = Keyfile::parse_lenient(&whole).unwrap();
        let kept = KeptGrants::of(&whole);
        assert_eq!(kept.above("home/Games/Heroic/x"), Some("~/Games"));
        assert_eq!(kept.above("~/Mods/x"), None);
        assert_eq!(kept.above("~/Games"), None);
    }

    /// An entry inside the app's own folder is negated like any other (amendment (n)). The folder
    /// itself needs no entry: Flatpak gives it to the app whatever the negation says.
    #[test]
    fn an_app_that_names_its_own_folder_gets_no_exemption() {
        let text = "[Application]\nname=org.a.Own\n\n[Context]\n\
                    filesystems=~/.var/app/org.a.Own;~/.var/app/org.a.Own/data/x:ro;\n";
        assert_eq!(
            negations(text).unwrap(),
            [
                "--nofilesystem=~/.var/app/org.a.Own",
                "--nofilesystem=~/.var/app/org.a.Own/data/x"
            ]
        );
    }

    #[test]
    fn a_parent_component_is_always_an_escape() {
        for entry in [
            "xdg-download/../.config",
            "xdg-download/../../../run/dbus:ro",
            "~/Games/..:ro",
            "/opt/../run",
            "xdg-run/app/../bus",
        ] {
            negated(entry);
        }
    }

    #[test]
    fn the_globals_identical_tokens_are_left_to_it() {
        // Escapes, which the global override negates itself in every mode: no per-app negation.
        for entry in [
            "host",
            "host:ro",
            "host-os",
            "home",
            "home:ro",
            "xdg-config",
            "xdg-data:ro",
            "xdg-run/bus",
            "xdg-run/systemd:ro",
        ] {
            global_token(entry);
        }
        // Other spellings are this function's.
        negated("host/");
        negated("host-os/usr");
        let bus = "[Context]\nsockets=wayland;session-bus;system-bus;pulseaudio;\n";
        assert!(negations(bus).unwrap().is_empty());
        assert!(socket_escapes("session-bus") && socket_escapes("system-bus"));
        assert!(!socket_escapes("wayland") && !socket_escapes("pulseaudio"));
    }

    #[test]
    fn the_floor_holds_the_globals_tokens_and_the_per_app_half_does_not() {
        let text = "[Context]\nfilesystems=home;xdg-download;xdg-run/x:ro;host:ro;/opt/x;\n\
                    sockets=wayland;session-bus;\n\n[Session Bus Policy]\n\
                    org.freedesktop.Flatpak=talk\norg.freedesktop.*=talk\na.b=talk\n";
        let every = [
            "--no-talk-name=org.freedesktop.*",
            "--no-talk-name=org.freedesktop.Flatpak",
            "--nofilesystem=home",
            "--nofilesystem=host",
            "--nofilesystem=xdg-run/x",
            "--nosocket=session-bus",
        ];
        assert_eq!(floor(text).unwrap(), every);
        // The per-app half: the floor minus the global's identical tokens, nothing else.
        assert_eq!(
            negations(text).unwrap(),
            [
                "--no-talk-name=org.freedesktop.*",
                "--nofilesystem=xdg-run/x"
            ]
        );
        assert!(floor("").unwrap().is_empty());
        assert!(floor("[Context]\nnot a line\n").is_err());
    }

    #[test]
    fn talk_name_wildcards_that_cover_a_denied_name() {
        let policy = "[Session Bus Policy]\norg.freedesktop.*=talk\norg.*=own\n*=talk\n\
                      org.freedesktop.Flatpak.*=talk\norg.freedesktop.systemd1.*=own\n\
                      org.freedesktop.Flatpak=talk\norg.freedesktop.portal.*=talk\n\
                      org.freedesktop.Notifications=talk\norg.mpris.MediaPlayer2.x=own\n\
                      org.freedesktop.Flatpakx.*=talk\norg.free*=talk\norg.freedesktop.see.*=see\n\
                      org.*=see\n";
        // The duplicate `org.*` key: the reader keeps the last one (see), as GKeyFile does.
        assert_eq!(
            negations(policy).unwrap(),
            vec![
                "--no-talk-name=*".to_owned(),
                "--no-talk-name=org.freedesktop.*".to_owned(),
                "--no-talk-name=org.freedesktop.Flatpak.*".to_owned(),
                "--no-talk-name=org.freedesktop.systemd1.*".to_owned(),
            ]
        );
        assert!(
            bus_escapes("org.freedesktop.Flatpak", "talk"),
            "the global's own"
        );
        assert!(bus_escapes("org.*", "own"));
        assert!(!bus_escapes("org.*", "none"));
        assert!(!bus_escapes("org.freedesktop.portal.*", "talk"));
    }

    #[test]
    fn negated_entries_and_other_groups_are_not_read() {
        let text = "[Application]\nname=a.b.c\nfilesystems=/run/dbus;\n\n[Context]\n\
                    filesystems=!xdg-run/x;!/run;xdg-download;\nshared=network;\n\n\
                    [System Bus Policy]\norg.freedesktop.systemd1=talk\n";
        assert!(negations(text).unwrap().is_empty());
        assert!(negations("").unwrap().is_empty());
    }

    #[test]
    fn each_negation_once_sorted_without_the_mode() {
        let text = "[Context]\nfilesystems=xdg-run/b:ro;/run/a;xdg-run/b;/run/a:create;\n";
        assert_eq!(
            negations(text).unwrap(),
            vec![
                "--nofilesystem=/run/a".to_owned(),
                "--nofilesystem=xdg-run/b".to_owned()
            ]
        );
    }

    #[test]
    fn an_unreadable_keyfile_is_an_error() {
        assert!(negations("[Context]\nthis is no keyfile line\n").is_err());
        assert!(negations("filesystems=/run/dbus;\n").is_err());
    }
}
