//! Flatpak as the services speak it: the grammar of an app id, the argument lists of the
//! `flatpak` commands more than one service runs (RUY-923, 03 §4.4) and the one builder of
//! `flatpak run` with the installation an app runs from (`run_command`, `installation_for`,
//! ADR-048 A15). Pure: no D-Bus;
//! running a command stays with each service (`ruya-store`'s `flatpak_cli.rs`, `ruya-play`'s
//! `Runner`). A rule two services need about Flatpak's own formats lives here, not in both.
//! No I/O, with one exception: `installation`, which only reads directory names (RUY-1377).

pub mod escape;
pub mod installation;
pub mod oars;
pub mod reserved;
pub mod scope;

use std::path::Path;

/// The system Flatpak remote `ruya-play` installs every `.play` app from. Only apps that came
/// from it carry files the console wrote (art, `trust.json`); `ruya-library` trusts nothing from
/// another remote (`.play` is a real top-level domain: Flathub may ship a `play.*` app).
/// `ruya-store` refuses to add a remote of this name (`Store1.AddRemote`, RUY-1270).
pub const PLAY_REMOTE: &str = "ruyaos-play-local";

/// A Flatpak application id: reverse-DNS, ASCII letters, digits, `_` and `-`, at least two dots,
/// no empty element, none starting with a digit, at most 255 characters (Flatpak's own limit).
/// Everything that reaches the `flatpak` command line has passed this.
pub fn valid_app_id(id: &str) -> bool {
    check_app_id(id).is_ok()
}

/// The first rule of the app-id grammar an id breaks (`check_app_id`). The parts are the dot-separated
/// elements of the id.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AppIdFault {
    /// More than 255 bytes.
    TooLong,
    /// Fewer than three parts.
    TooFewParts,
    /// Two dots in a row, or a dot at either end.
    EmptyPart,
    /// This part starts with a digit.
    LeadingDigit(String),
    /// This part has a character other than ASCII letters, digits, `_` and `-`.
    BadChar(String),
    /// The id starts with `-`, which `flatpak` would read as an option.
    LeadingDash,
}

/// `valid_app_id` with the reason: the first rule broken, checked in the order of `AppIdFault`
/// (the parts left to right, the leading dash last).
pub fn check_app_id(id: &str) -> Result<(), AppIdFault> {
    if id.len() > 255 {
        return Err(AppIdFault::TooLong);
    }
    if id.split('.').count() < 3 {
        return Err(AppIdFault::TooFewParts);
    }
    for part in id.split('.') {
        if part.is_empty() {
            return Err(AppIdFault::EmptyPart);
        }
        if part.starts_with(|c: char| c.is_ascii_digit()) {
            return Err(AppIdFault::LeadingDigit(part.to_owned()));
        }
        if !part
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
        {
            return Err(AppIdFault::BadChar(part.to_owned()));
        }
    }
    if id.starts_with('-') {
        return Err(AppIdFault::LeadingDash);
    }
    Ok(())
}

/// The longest app id Session1 takes: the id is part of the unit name `ruya-app-<user>-<id>.service`
/// and of the `ruya-session` arguments, which stay far below the unit-name limit
/// (`api/dbus/org.ruyaos.Session1.xml`). Shorter than Flatpak's own 255.
pub const MAX_SESSION_APP_ID: usize = 120;

/// An app id a session may run: `valid_app_id` and at most `MAX_SESSION_APP_ID` characters. The
/// check of `ruya-session` and of everything that names a running app (`ruya-inputd`'s routing,
/// `ruya-devices`' parking list).
pub fn valid_session_app_id(id: &str) -> bool {
    id.len() <= MAX_SESSION_APP_ID && valid_app_id(id)
}

/// `flatpak override` without `--reset` or `--show`: the arguments around the withdraw arguments
/// (the arguments after `flatpak`).
pub fn override_command(id: &str, args: &[String]) -> Vec<String> {
    let mut out = vec!["override".to_owned(), "--system".to_owned()];
    out.extend(args.iter().cloned());
    out.push(id.to_owned());
    out
}

/// `flatpak override --system --reset <id>`: removes the app's override, whoever wrote it. Every
/// uninstall runs it (`ruya-store`'s `Store::drop_override`, `ruya-play`'s `Commit::uninstall`),
/// so no withdrawal outlives its app.
pub fn reset_command(id: &str) -> Vec<String> {
    ["override", "--system", "--reset", id]
        .map(str::to_owned)
        .to_vec()
}

/// `flatpak override --system --show <id>`: the override keyfile, empty without one.
pub fn show_command(id: &str) -> Vec<String> {
    ["override", "--system", "--show", id]
        .map(str::to_owned)
        .to_vec()
}

/// The `FLATPAK_USER_DIR` of every `flatpak run` (ADR-048 A15 amendment c): an empty directory
/// of the image (RUY-1456 ships it), so no per-user installation and no user override, which
/// would beat the system's global override, is ever read. `run_command` sets it.
pub const NO_USER_DIR: &str = "/usr/share/ruyaos/flatpak/no-user";

/// Where the system installation (`--system`) lives. A reader of an installed app's files takes
/// its directory from `installation_for(id).root()`, never from this constant.
pub const SYSTEM_ROOT: &str = "/var/lib/flatpak";

/// Where the image's own installation `ruyaos` lives (ADR-048 A15.6; read-only, made by the
/// image build, RUY-1368).
pub const IMAGE_ROOT: &str = "/usr/lib/ruyaos/flatpak";

/// A Flatpak installation an app is run from and its files are read in.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Installation {
    /// The system installation under `SYSTEM_ROOT`: everything the Store and `ruya-play` install.
    System,
    /// The image's installation `ruyaos` under `IMAGE_ROOT` (ADR-048 A15.6).
    Image,
}

impl Installation {
    /// The `flatpak run` option that picks this installation and no other.
    pub fn option(self) -> &'static str {
        match self {
            Installation::System => "--system",
            Installation::Image => "--installation=ruyaos",
        }
    }

    /// The installation's directory (`<root>/app/<id>/current` for an installed app).
    pub fn root(self) -> &'static Path {
        Path::new(match self {
            Installation::System => SYSTEM_ROOT,
            Installation::Image => IMAGE_ROOT,
        })
    }
}

/// The namespace reserved for the apps the image ships (ADR-048 A15.6): an id that starts with it
/// is an app of the image's installation, never of the system installation. `installation_for`
/// is the only reader; a fixture or a store app under it would be run from the image.
pub const IMAGE_APP_PREFIX: &str = "org.ruyaos.";

/// The installation `app_id` is run from and read in (ADR-048 A15.6): the one place that decides
/// it. `Installation::Image` for the ids under `IMAGE_APP_PREFIX`, `Installation::System` for every
/// other id (`org.ruyaos` without the dot and `org.ruyaosx.*` included).
pub fn installation_for(app_id: &str) -> Installation {
    if app_id.starts_with(IMAGE_APP_PREFIX) {
        Installation::Image
    } else {
        Installation::System
    }
}

/// A change to a child's environment: a value to set, or `None` to remove the variable.
pub type EnvChange = (String, Option<String>);

/// A `flatpak run`: its argument list (`flatpak` by name, found on the runner's `PATH`) and the
/// changes to the runner's environment it runs with.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RunCommand {
    pub argv: Vec<String>,
    pub env: Vec<EnvChange>,
}

const USER_DIR_VAR: &str = "FLATPAK_USER_DIR";
const NOTIFY_VAR: &str = "NOTIFY_SOCKET";

/// Does `run_command` decide this variable for every run (`FLATPAK_USER_DIR`, `NOTIFY_SOCKET`)?
/// A caller's own value for it is never used: `run_command` drops it, and a unit that wraps the
/// run (ruya-session's `app-run`, whose `NOTIFY_SOCKET` is its service manager's) leaves it out.
pub fn run_owns(key: &str) -> bool {
    key == USER_DIR_VAR || key == NOTIFY_VAR
}

/// The one builder of `flatpak run` (ADR-048 A15 amendment c): `flatpak run <the installation's
/// option> <options> <app_id> <args>`, with `env`, then `FLATPAK_USER_DIR=NO_USER_DIR` and
/// `NOTIFY_SOCKET` removed (an entry of `env` for either is dropped, so no caller changes them).
/// No service writes `flatpak run` itself (`scripts/lint-shared-homes.ps1`). `options` are the
/// caller's own (`--device=input`); the id is checked here (`check_app_id`), so it is never read
/// as an option.
pub fn run_command(
    app_id: &str,
    installation: Installation,
    options: &[&str],
    args: &[String],
    env: &[EnvChange],
) -> Result<RunCommand, AppIdFault> {
    check_app_id(app_id)?;
    let mut argv = vec![
        "flatpak".to_owned(),
        "run".to_owned(),
        installation.option().to_owned(),
    ];
    argv.extend(options.iter().map(|&o| o.to_owned()));
    argv.push(app_id.to_owned());
    argv.extend(args.iter().cloned());
    let mut env: Vec<EnvChange> = env
        .iter()
        .filter(|(key, _)| !run_owns(key))
        .cloned()
        .collect();
    env.push((USER_DIR_VAR.to_owned(), Some(NO_USER_DIR.to_owned())));
    env.push((NOTIFY_VAR.to_owned(), None));
    Ok(RunCommand { argv, env })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| (*s).to_owned()).collect()
    }

    #[test]
    fn app_ids() {
        assert!(valid_app_id("org.example.Racer"));
        assert!(valid_app_id("org.ruyaos.Test_App-2"));
        assert!(valid_app_id("play.com.example.mini"));
        for bad in [
            "",
            "Racer",
            "org.example",
            "-org.example.Racer",
            "org..Racer",
            "org.1example.Racer",
            "org.example.Racer --user",
            "org.example.Rac/er",
            "org.example.Racer\n",
        ] {
            assert!(!valid_app_id(bad), "{bad:?}");
        }
        assert!(valid_app_id(&format!("org.a.{}", "x".repeat(249))));
        assert!(!valid_app_id(&format!("org.a.{}", "x".repeat(250))));
    }

    #[test]
    fn each_app_id_fault() {
        let fault = |id: &str| check_app_id(id).unwrap_err();
        assert_eq!(check_app_id("org.example.Racer"), Ok(()));
        assert_eq!(
            fault(&format!("org.a.{}", "x".repeat(250))),
            AppIdFault::TooLong
        );
        assert_eq!(fault("org.example"), AppIdFault::TooFewParts);
        assert_eq!(fault(""), AppIdFault::TooFewParts);
        assert_eq!(fault("org..Racer"), AppIdFault::EmptyPart);
        assert_eq!(fault("org.example."), AppIdFault::EmptyPart);
        assert_eq!(
            fault("org.1example.Racer"),
            AppIdFault::LeadingDigit("1example".into())
        );
        assert_eq!(
            fault("org.exa mple.Racer"),
            AppIdFault::BadChar("exa mple".into())
        );
        assert_eq!(fault("-org.example.Racer"), AppIdFault::LeadingDash);
    }

    #[test]
    fn session_app_ids_stop_at_120() {
        assert!(valid_session_app_id("org.example.Racer"));
        assert!(!valid_session_app_id("Racer"));
        let max = format!("org.a.{}", "x".repeat(MAX_SESSION_APP_ID - 6));
        assert_eq!(max.len(), MAX_SESSION_APP_ID);
        assert!(valid_session_app_id(&max));
        assert!(!valid_session_app_id(&format!("{max}x")));
        assert!(valid_app_id(&format!("{max}x")));
    }

    #[test]
    fn override_command_wraps_the_arguments() {
        assert_eq!(
            override_command("org.example.Racer", &args(&["--unshare=network"])),
            args(&[
                "override",
                "--system",
                "--unshare=network",
                "org.example.Racer"
            ])
        );
    }

    #[test]
    fn reset_command_is_fixed() {
        assert_eq!(
            reset_command("org.example.Racer"),
            args(&["override", "--system", "--reset", "org.example.Racer"])
        );
    }

    #[test]
    fn the_reserved_namespace_runs_from_the_image_installation() {
        // ADR-048 A15.6: every id under `org.ruyaos.` is an app of the image's installation.
        for id in [
            "org.ruyaos.RomManager",
            "org.ruyaos.Test",
            "org.ruyaos.Platform.Ext",
        ] {
            assert_eq!(installation_for(id), Installation::Image, "{id}");
        }
    }

    #[test]
    fn every_other_id_runs_from_the_system_installation() {
        // Third-party and `.play` ids, a fixture namespace, and the near misses of the prefix: no
        // dot after `ruyaos`, a longer word, another case.
        for id in [
            "org.example.Racer",
            "com.valvesoftware.Steam",
            "play.com.example.hop",
            "test.ruyaos.fixture.Racer",
            "org.ruyaos",
            "org.ruyaosx.Y",
            "org.RuyaOS.Racer",
            "com.org.ruyaos.Racer",
        ] {
            assert_eq!(installation_for(id), Installation::System, "{id}");
        }
    }

    #[test]
    fn the_installations_name_their_option_and_root() {
        assert_eq!(Installation::System.option(), "--system");
        assert_eq!(Installation::Image.option(), "--installation=ruyaos");
        assert_eq!(Installation::System.root(), Path::new("/var/lib/flatpak"));
        assert_eq!(
            Installation::Image.root(),
            Path::new("/usr/lib/ruyaos/flatpak")
        );
    }

    #[test]
    fn run_command_names_the_installation_and_sets_the_user_dir() {
        let env = |pairs: &[(&str, Option<&str>)]| -> Vec<EnvChange> {
            pairs
                .iter()
                .map(|(k, v)| ((*k).to_owned(), v.map(str::to_owned)))
                .collect()
        };
        let run = run_command(
            "org.example.Racer",
            Installation::System,
            &["--device=input"],
            &args(&["-fullscreen"]),
            &env(&[("WAYLAND_DISPLAY", Some("wayland-0")), ("DISPLAY", None)]),
        )
        .expect("valid");
        assert_eq!(
            run.argv,
            args(&[
                "flatpak",
                "run",
                "--system",
                "--device=input",
                "org.example.Racer",
                "-fullscreen"
            ])
        );
        assert_eq!(
            run.env,
            env(&[
                ("WAYLAND_DISPLAY", Some("wayland-0")),
                ("DISPLAY", None),
                (
                    "FLATPAK_USER_DIR",
                    Some("/usr/share/ruyaos/flatpak/no-user")
                ),
                ("NOTIFY_SOCKET", None),
            ])
        );
        let image =
            run_command("org.ruyaos.Test", Installation::Image, &[], &[], &[]).expect("valid");
        assert_eq!(
            image.argv,
            args(&["flatpak", "run", "--installation=ruyaos", "org.ruyaos.Test"])
        );
    }

    #[test]
    fn no_caller_changes_the_user_dir_or_keeps_the_notify_socket() {
        let run = run_command(
            "org.example.Racer",
            Installation::System,
            &[],
            &[],
            &[
                (
                    "FLATPAK_USER_DIR".to_owned(),
                    Some("/home/x/.local".to_owned()),
                ),
                ("NOTIFY_SOCKET".to_owned(), Some("/run/x/notify".to_owned())),
                ("FLATPAK_USER_DIR".to_owned(), None),
            ],
        )
        .expect("valid");
        assert_eq!(
            run.env,
            [
                ("FLATPAK_USER_DIR".to_owned(), Some(NO_USER_DIR.to_owned())),
                ("NOTIFY_SOCKET".to_owned(), None),
            ]
        );
        assert!(run_owns("FLATPAK_USER_DIR") && run_owns("NOTIFY_SOCKET"));
        assert!(!run_owns("WAYLAND_DISPLAY") && !run_owns("notify_socket"));
    }

    #[test]
    fn run_command_refuses_an_id_that_could_be_an_option() {
        for bad in [
            "--command=sh",
            "org.example",
            "org.example.Racer --user",
            "",
        ] {
            assert!(
                run_command(bad, Installation::System, &[], &[], &[]).is_err(),
                "{bad:?}"
            );
        }
    }

    #[test]
    fn show_command_is_fixed() {
        assert_eq!(
            show_command("org.example.Racer"),
            args(&["override", "--system", "--show", "org.example.Racer"])
        );
    }
}
