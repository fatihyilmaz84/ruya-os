//! The sandbox floor's per-app half (ADR-048 A15 amendment (b) and (g), RUY-1482): which entries of
//! a Flatpak metadata or override keyfile reach code outside the sandbox, so the console negates
//! them in the app's own override. The global override (`flatpak_global_denies`, amendment (a))
//! negates its tokens for every app, but a negation removes only the identical token: every other
//! spelling of an escape is negated per app, from the metadata about to be deployed, by
//! `ruya-store`. Pure: keyfile text in, negation arguments out.
//!
//! The classes (each spelling with its mode, a later entry never saving an earlier one):
//! - every `xdg-run` entry (bare, `xdg-run/`, any subpath), in any mode, except the baseline's
//!   exact [`RUN_KEEP`] tokens and a clean `xdg-run/app/<x>...`;
//! - every absolute path under `/run` or `/var/run`, in any mode, except an exact [`RUN_KEEP`]
//!   token, [`REMOVABLE_MEDIA`] and below in any mode, and [`RUN_DATA_RO`] and below read-only;
//!   both exceptions only for a clean spelling (no `.`, `..` or empty component);
//! - a path that contains one of those (`/`, `/var`), in any mode;
//! - `host`, `host-os` and every spelling of `home` (`~`, `~/`, `home/`), in any mode, as the
//!   global's identical token;
//! - bare `xdg-config` and `xdg-data` (`xdg-config/` included), in any mode;
//! - every writable entry under a home dot-path (`~/.x`, `home/.x`), under `xdg-config/`,
//!   `xdg-data/`, `xdg-cache` or `xdg-state`, or under an absolute home path (`/home`,
//!   `/var/home`, or a path containing them);
//! - any entry with a `..` component, in any mode (it can lead anywhere);
//! - the session bus `sockets` the global denies;
//! - every `[Session Bus Policy]` name that talks to or owns a denied name, a wildcard
//!   (`org.freedesktop.*`) covering one included.
//!
//! Read-only entries outside `/run` and `xdg-run` stay. [`negations`] leaves out what the global
//! override already negates with the identical token; [`filesystem_escapes`] and [`bus_escapes`]
//! name every escape, those included (a positive per-app entry would beat the global one).

use std::collections::BTreeSet;

use ruya_keyfile::{Keyfile, KeyfileError};

/// The global override's denies, as `flatpak override` options: exactly
/// `image/security-baseline.json` `flatpak_global_denies` (a test holds them equal) and the
/// image's `global-override` file (`lint-flatpak-global.ps1`).
pub const GLOBAL_DENIES: [&str; 11] = [
    "--no-talk-name=org.freedesktop.Flatpak",
    "--no-talk-name=org.freedesktop.systemd1",
    "--nosocket=session-bus",
    "--nosocket=system-bus",
    "--nofilesystem=host",
    "--nofilesystem=host-os",
    "--nofilesystem=home",
    "--nofilesystem=xdg-config",
    "--nofilesystem=xdg-data",
    "--nofilesystem=xdg-run/bus",
    "--nofilesystem=xdg-run/systemd",
];

/// What an app keeps under the runtime folder and `/run`, each the exact token in any mode:
/// `image/security-baseline.json` `flatpak_run_keep` (a test holds them equal).
pub const RUN_KEEP: [&str; 2] = ["xdg-run/pipewire-0", "/run/udev"];

/// Console data under `/run` an app may read, never write (amendment (g)): the folder and what
/// lies below it, read-only, spelled clean. `image/security-baseline.json` `flatpak_run_data_ro`
/// (a test holds them equal).
pub const RUN_DATA_RO: [&str; 1] = ["/run/ruya-ui"];

/// The removable drives (amendment (b), architect's ruling): mounted `nosuid,nodev,noexec`, no bus
/// and no unit folder, so data: kept in both modes, spelled clean.
pub const REMOVABLE_MEDIA: &str = "/run/media";

/// The mode of a `filesystems` entry.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    ReadOnly,
    ReadWrite,
    Create,
}

/// A `filesystems` entry as Flatpak reads it: the path, and the mode its last `:` suffix names
/// (`ro`, `rw`, `create`). Without one, or with another suffix, the whole entry is the path and
/// it counts as read-write. The one splitter of the services (`ruya-store`'s `overrides.rs` cuts
/// the mode off with it).
pub fn split_mode(entry: &str) -> (&str, Mode) {
    match entry.rsplit_once(':') {
        Some((path, "ro")) => (path, Mode::ReadOnly),
        Some((path, "rw")) => (path, Mode::ReadWrite),
        Some((path, "create")) => (path, Mode::Create),
        _ => (entry, Mode::ReadWrite),
    }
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

/// Whether the `filesystems` entry `entry` (with its mode) reaches outside the sandbox: one of the
/// classes of the module text, the global override's own tokens included.
pub fn filesystem_escapes(entry: &str) -> bool {
    let (path, mode) = split_mode(entry);
    let writable = mode != Mode::ReadOnly;
    if global("--nofilesystem", path) {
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
    let parts: Vec<&str> = raw
        .into_iter()
        .filter(|c| !c.is_empty() && *c != ".")
        .collect();
    if RUN_KEEP.contains(&path) {
        return false;
    }
    if absolute {
        absolute_escapes(&parts, clean, writable)
    } else {
        relative_escapes(&parts, clean, writable)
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
        ["home", ..] | ["var", "home", ..] => writable,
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

/// `parts`: the path's components without the empty and `.` ones.
fn relative_escapes(parts: &[&str], clean: bool, writable: bool) -> bool {
    match parts {
        ["host" | "host-os", ..] => true,
        // A spelling of `home`, which the global negates in every mode.
        ["home" | "~"] => true,
        ["home" | "~", first, ..] => writable && first.starts_with('.'),
        ["xdg-run", "app", _, ..] => !clean,
        ["xdg-run", ..] => true,
        ["xdg-config" | "xdg-data"] => true,
        ["xdg-config" | "xdg-data" | "xdg-cache" | "xdg-state", ..] => writable,
        _ => false,
    }
}

/// Whether `[Session Bus Policy] name=policy` reaches a name the global override denies: talk or
/// own (any policy but `see` and `none`) of a denied name or of a wildcard covering one.
pub fn bus_escapes(name: &str, policy: &str) -> bool {
    if matches!(policy.trim(), "see" | "none") {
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

/// The granted entries of a keyfile list value (`a;!b;c;`): `!` ones and empty ones left out.
fn granted(value: Option<&str>) -> impl Iterator<Item = &str> {
    value
        .unwrap_or("")
        .split(';')
        .map(str::trim)
        .filter(|e| !e.is_empty() && !e.starts_with('!'))
}

/// The per-app floor of a metadata or override keyfile: one `flatpak override` negation for every
/// granted entry that escapes and that the global override does not negate with the identical
/// token, sorted, each once (`--nofilesystem=<path>` without the mode, `--no-talk-name=<name>`).
/// A text the keyfile reader cannot read is an error: the caller fails rather than deploy an app
/// whose floor it does not know.
pub fn negations(keyfile: &str) -> Result<Vec<String>, KeyfileError> {
    let file = Keyfile::parse_lenient(keyfile)?;
    let mut out = BTreeSet::new();
    if let Some(context) = file.group("Context") {
        for entry in granted(context.get("filesystems")) {
            let path = split_mode(entry).0;
            if filesystem_escapes(entry) && !global("--nofilesystem", path) {
                out.insert(format!("--nofilesystem={path}"));
            }
        }
        for name in granted(context.get("sockets")) {
            if socket_escapes(name) && !global("--nosocket", name) {
                out.insert(format!("--nosocket={name}"));
            }
        }
    }
    if let Some(bus) = file.group("Session Bus Policy") {
        for name in bus.keys() {
            if bus_escapes(name, bus.get(name).unwrap_or("")) && !global("--no-talk-name", name) {
                out.insert(format!("--no-talk-name={name}"));
            }
        }
    }
    Ok(out.into_iter().collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The floor of one `filesystems` entry.
    fn floor(entry: &str) -> Vec<String> {
        negations(&format!("[Context]\nfilesystems={entry};\n")).unwrap()
    }

    fn negated(entry: &str) {
        let path = split_mode(entry).0;
        assert_eq!(
            floor(entry),
            vec![format!("--nofilesystem={path}")],
            "{entry} is negated"
        );
    }

    fn kept(entry: &str) {
        assert!(floor(entry).is_empty(), "{entry} is kept");
        assert!(!filesystem_escapes(entry), "{entry} is no escape");
    }

    #[test]
    fn the_mode_is_the_last_known_suffix() {
        assert_eq!(
            split_mode("xdg-download:ro"),
            ("xdg-download", Mode::ReadOnly)
        );
        assert_eq!(split_mode("/run/media:rw"), ("/run/media", Mode::ReadWrite));
        assert_eq!(split_mode("~/x:create"), ("~/x", Mode::Create));
        assert_eq!(split_mode("home"), ("home", Mode::ReadWrite));
        assert_eq!(split_mode("/a:b:ro"), ("/a:b", Mode::ReadOnly));
        // An unknown suffix is no mode: the whole entry, read-write.
        assert_eq!(
            split_mode("/run/x:bogus"),
            ("/run/x:bogus", Mode::ReadWrite)
        );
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
            "xdg-run/app/com.example.Other/x:ro",
        ] {
            kept(entry);
        }
        for entry in [
            "/run",
            "/run:ro",
            "/run/",
            "/var/run",
            "/run/dbus/system_bus_socket:ro",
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
            "xdg-run",
            "xdg-run:ro",
            "xdg-run/",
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
        for entry in ["/", "/:ro", "//", "/var", "/var:ro", "/var:rw", "/./var"] {
            negated(entry);
        }
        for entry in [
            "/var/home",
            "/var/home/ruya-p1",
            "/home/ruya-p1/.config",
            "/var/home/ruya-p1/Games:create",
            "/home",
        ] {
            negated(entry);
        }
        for entry in [
            "/var/home:ro",
            "/home/ruya-p1/.config:ro",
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
        for entry in [
            "~",
            "~/",
            "home/",
            "~:ro",
            "home/:ro",
            "~/.config",
            "home/.local/share",
        ] {
            negated(entry);
        }
        negated("~/.var/app/x:create");
        for entry in [
            "~/.config:ro",
            "~/Games",
            "home/Games:rw",
            "~/x/.y",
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
            "xdg-state:rw",
            "xdg-state/x",
        ] {
            negated(entry);
        }
        for entry in [
            "xdg-config/MangoHud:ro",
            "xdg-data/Steam:ro",
            "xdg-cache:ro",
            "xdg-state/x:ro",
            "xdg-download",
            "xdg-music:ro",
            "xdg-documents/Saves",
            "host-etc",
        ] {
            kept(entry);
        }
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
            assert!(filesystem_escapes(entry), "{entry}");
            assert!(floor(entry).is_empty(), "{entry}: the global negates it");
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
