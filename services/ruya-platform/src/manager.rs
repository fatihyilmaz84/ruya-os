//! The gate of the manager doors: the interfaces of Platform1 that serve the image's own apps alone
//! (`roms_manage.rs`, `saves_manage.rs`). Each door says what it asks of a caller ([`Door`]); who gets in is decided here,
//! in this order on every call:
//!
//! 1. the caller's identity and rate (`Platform::identify_caller`, the active profile only);
//! 2. the admission list ([`MANAGER_APPS_FILE`], [`ManagerApps`]): the app's line names this door;
//! 3. the launch: a live launch record of that app for the instance's (profile, scope),
//!    `Grants::launched` (the binding, ADR-048 A15.5 and amendment k.6), and the instance's `[Instance]`
//!    keys ([`instance_keys_refusal`]: the image's installation, the console's context options, no
//!    `--app-path` and the like; amendment l);
//! 4. the door's rule for guests ([`Guests`]);
//! 5. the door's capability (allowed while unset; the player may deny it);
//! 6. the role, for what only an admin may do;
//!
//! and only then does a door look at an argument: an app that is not admitted learns nothing of what
//! it sent. Every refusal is `not-allowed`. The same gate, its rate aside, runs again for every signal
//! at send time ([`recipients`]).

use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Mutex;
use std::time::Instant;

use ruya_flatpak::reserved::{extensions_admissible, ExtensionsKey, ImageExtensions, ReservedRefs};
use ruya_flatpak::{launch_extra_args, recorded_extra_args, valid_app_id, RUN_CONTEXT_ARGS};

use crate::capabilities::{State, ROMS_MANAGE, SAVES_MANAGE};
use crate::door::{with, Gate, Platform};
use crate::identity::{parse_flatpak_info, Caller, Identity, InstanceKeys};
use crate::Status;

/// The image's admission list: an app id and its door per line, `#` comments (owner 2026-11-29:
/// first-party apps only in v1).
pub const MANAGER_APPS_FILE: &str = "/usr/share/ruyaos/platform/manager-apps";

/// The image's read-only Flatpak installation's apps (`/etc/flatpak/installations.d/ruyaos.conf`,
/// `ruya_flatpak::IMAGE_ROOT`): a manager app is admitted only when its instance runs from
/// `<this>/<its id>/` (ADR-048 A15 amendment l.4).
pub const IMAGE_APPS: &str = "/usr/lib/ruyaos/flatpak/app";

/// The image's installation's runtimes: a manager app's instance must run with a runtime from
/// below it (ADR-048 A15 amendment l.4).
pub const IMAGE_RUNTIMES: &str = "/usr/lib/ruyaos/flatpak/runtime";

// ---- the admission list ----

/// The doors an app of the list may have, each by its capability.
const DOORS: [&str; 2] = [ROMS_MANAGE, SAVES_MANAGE];

/// The apps the manager doors admit, each to its one door.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ManagerApps(BTreeMap<String, &'static str>);

impl ManagerApps {
    /// The file's text: `<app id> <door>` per line, blank lines and `#` lines skipped. Any other line, a
    /// door that is none of [`DOORS`] and an app that is named twice fail the whole file (fail closed: the
    /// caller admits nobody).
    pub fn parse(text: &str) -> Result<ManagerApps, String> {
        let mut apps = BTreeMap::new();
        for (n, line) in text.lines().enumerate() {
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let wrong = |what: &str| Err(format!("line {}: {what}", n + 1));
            let words: Vec<&str> = line.split_whitespace().collect();
            let [app_id, door] = words[..] else {
                return wrong("not an app id and its door");
            };
            if !valid_app_id(app_id) {
                return wrong("not an app id");
            }
            let Some(door) = DOORS.into_iter().find(|d| *d == door) else {
                return wrong("no such door");
            };
            if apps.insert(app_id.to_owned(), door).is_some() {
                return wrong("the app is named twice");
            }
        }
        Ok(ManagerApps(apps))
    }

    /// The file at `path`; unreadable or invalid is an error (the caller logs it once and admits
    /// nobody).
    pub fn read(path: &Path) -> Result<ManagerApps, String> {
        let text =
            std::fs::read_to_string(path).map_err(|err| format!("{}: {err}", path.display()))?;
        ManagerApps::parse(&text).map_err(|err| format!("{}: {err}", path.display()))
    }

    /// Does the list give `app_id` the door of `capability`?
    pub fn admits(&self, app_id: &str, capability: &str) -> bool {
        self.0.get(app_id).is_some_and(|door| *door == capability)
    }

    /// The listed (app id, door), by app id.
    pub fn iter(&self) -> impl Iterator<Item = (&str, &'static str)> {
        self.0.iter().map(|(app_id, door)| (app_id.as_str(), *door))
    }
}

// ---- the instance ----

/// Why the `[Instance]` keys of an instance of `app_id` do not admit it to the manager door, the
/// name of the first key that fails; `None` when they all pass (ADR-048 A15.5 as amended by l.2-4).
/// Strings only, never a look at the file system: `app-path` lies under
/// [`IMAGE_APPS`]`/<app_id>/` and `runtime-path` under [`IMAGE_RUNTIMES`]`/` (both without `..`,
/// `identity.rs`); `original-app-path` and `original-runtime-path` are absent (an empty value is
/// there); `extra-args` is what a console launch records (`ruya_flatpak::launch_extra_args`);
/// `devel`, `build` and `sandbox` are absent or `false`; every `runtime-extensions` and every
/// `app-extensions` entry is the image's own at its deployed commit or a shared point's
/// (`ruya_flatpak::reserved::extensions_admissible` against `image`, amendment (m).5 and ADR-053;
/// an absent `app-extensions` passes only for an app whose image metadata declares no extension
/// point; `None`, the image's extensions could not be read, refuses). Defence in depth: a plain
/// `flatpak run --installation=ruyaos --device=input <id>` passes every one of them, and only
/// its missing launch record refuses it ([`admits`]).
pub fn instance_keys_refusal(
    app_id: &str,
    keys: &InstanceKeys,
    image: Option<&ImageExtensions>,
) -> Option<&'static str> {
    let app_root = format!("{IMAGE_APPS}/{app_id}/");
    let runtime_root = format!("{IMAGE_RUNTIMES}/");
    let under = |path: &Option<String>, root: &str| {
        path.as_deref().is_some_and(|path| path.starts_with(root))
    };
    let unset = |flag: &Option<String>| matches!(flag.as_deref(), None | Some("false"));
    let admissible = |key: ExtensionsKey<'_>, recorded: &Option<String>| {
        image.is_some_and(|image| extensions_admissible(key, recorded.as_deref(), image))
    };
    if !under(&keys.app_path, &app_root) {
        Some("app-path")
    } else if !under(&keys.runtime_path, &runtime_root) {
        Some("runtime-path")
    } else if keys.original_app_path.is_some() {
        Some("original-app-path")
    } else if keys.original_runtime_path.is_some() {
        Some("original-runtime-path")
    } else if !launch_extra_args(keys.extra_args.as_deref()) {
        Some("extra-args")
    } else if !unset(&keys.devel) {
        Some("devel")
    } else if !unset(&keys.build) {
        Some("build")
    } else if !unset(&keys.sandbox) {
        Some("sandbox")
    } else if !admissible(ExtensionsKey::Runtime, &keys.runtime_extensions) {
        Some(ExtensionsKey::Runtime.name())
    } else if !admissible(ExtensionsKey::App(app_id), &keys.app_extensions) {
        Some(ExtensionsKey::App(app_id).name())
    } else {
        None
    }
}

/// Is the instance `who` one the console launched from the image's installation (ADR-048 A15.5
/// as amended by l and m)? A live launch record of its app for its (profile, scope)
/// (`Grants::launched`: the binding), and its `[Instance]` keys ([`instance_keys_refusal`]).
fn launched_from_image(door: &Platform, who: &Identity) -> bool {
    door.grants().launched(who)
        && instance_keys_refusal(&who.app_id, &who.instance, door.image_extensions()).is_none()
}

/// `ruya-platform --check-instance` (vm-platform-check.sh imageinst, ADR-048 A15 amendment l.5):
/// the `.flatpak-info` `info` judged by the manager door's own key rule against the image's
/// extensions `image` (`None`: unreadable), without the launch record. One line per key the rule
/// reads (`<key>=<value>`, `(none)` when absent, the raw `extra-args`, `runtime-extensions` and
/// `app-extensions` as written, ADR-053) and a last line, `keys: admitted` or `keys: refused (<key>)`; the bool is the
/// verdict. A file that is no `.flatpak-info` is `keys: refused (flatpak-info)`.
pub fn check_instance(info: &[u8], image: Option<&ImageExtensions>) -> (String, bool) {
    let Some(info) = parse_flatpak_info(info) else {
        return ("keys: refused (flatpak-info)\n".to_owned(), false);
    };
    let k = &info.instance;
    let mut out = format!("app={}\ninstance-id={}\n", info.app_id, info.instance_id);
    for (key, value) in [
        ("app-path", &k.app_path),
        ("runtime-path", &k.runtime_path),
        ("original-app-path", &k.original_app_path),
        ("original-runtime-path", &k.original_runtime_path),
        ("extra-args", &k.extra_args),
        ("devel", &k.devel),
        ("build", &k.build),
        ("sandbox", &k.sandbox),
        ("runtime-extensions", &k.runtime_extensions),
        ("app-extensions", &k.app_extensions),
    ] {
        out.push_str(&format!("{key}={}\n", value.as_deref().unwrap_or("(none)")));
    }
    let refusal = instance_keys_refusal(&info.app_id, k, image);
    match refusal {
        None => out.push_str("keys: admitted\n"),
        Some(key) => out.push_str(&format!("keys: refused ({key})\n")),
    }
    (out, refusal.is_none())
}

/// The extension and its commit [`image_launch_info`] records: the image runtime's GL driver.
pub const IMAGE_LAUNCH_EXTENSION: (&str, &str) = (
    "org.fedoraproject.Platform.GL.default",
    "c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00c0ffee00",
);

/// The extension and its commit [`image_launch_info`] records in `app-extensions`: the Platform
/// extension every image app declares a point for (ADR-053).
pub const IMAGE_LAUNCH_APP_EXTENSION: (&str, &str) = (
    "org.ruyaos.Platform",
    "decaf000decaf000decaf000decaf000decaf000decaf000decaf000decaf000",
);

/// The image's extensions that admit [`image_launch_info`]'s record: [`IMAGE_LAUNCH_EXTENSION`]
/// and [`IMAGE_LAUNCH_APP_EXTENSION`] deployed, every app with an extension point (as every
/// image app has), nothing reserved (the developer mock and the tests; the console reads its
/// own, `ImageExtensions::read`).
pub fn image_launch_extensions() -> ImageExtensions {
    ImageExtensions::new(
        [IMAGE_LAUNCH_EXTENSION, IMAGE_LAUNCH_APP_EXTENSION]
            .map(|(id, commit)| (id.to_owned(), commit.to_owned())),
        [],
        ReservedRefs::default(),
    )
}

/// The app's commit [`image_launch_info`] records in `app-path`.
pub const IMAGE_LAUNCH_COMMIT: &str =
    "facade00facade00facade00facade00facade00facade00facade00facade00";

/// The `.flatpak-info` of a console launch of the image app `app_id` as instance `instance_id`,
/// as Flatpak writes it for Session1's run (ADR-048 A15 amendment l): `app-path` below
/// [`IMAGE_APPS`]`/<app_id>/`, `runtime-path` below [`IMAGE_RUNTIMES`], `extra-args` of
/// `ruya_flatpak::RUN_CONTEXT_ARGS`, `runtime-extensions` of [`IMAGE_LAUNCH_EXTENSION`],
/// `app-extensions` of [`IMAGE_LAUNCH_APP_EXTENSION`], nothing else. `changes` set an `[Instance]` key (`Some(value)`) or remove one (`None`). The developer
/// mock serves it (with no change, and [`image_launch_extensions`]) and the tests start from it;
/// never a judge, that is [`instance_keys_refusal`].
pub fn image_launch_info(
    app_id: &str,
    instance_id: &str,
    changes: &[(&str, Option<&str>)],
) -> String {
    let mut keys: Vec<(String, String)> = vec![
        ("instance-id".into(), instance_id.into()),
        (
            "app-path".into(),
            format!("{IMAGE_APPS}/{app_id}/x86_64/stable/{IMAGE_LAUNCH_COMMIT}/files"),
        ),
        (
            "runtime-path".into(),
            format!("{IMAGE_RUNTIMES}/org.fedoraproject.KDE6Platform/x86_64/f44/c0ffee/files"),
        ),
        ("extra-args".into(), recorded_extra_args(RUN_CONTEXT_ARGS)),
        (
            "runtime-extensions".into(),
            format!("{}={}", IMAGE_LAUNCH_EXTENSION.0, IMAGE_LAUNCH_EXTENSION.1),
        ),
        (
            "app-extensions".into(),
            format!(
                "{}={}",
                IMAGE_LAUNCH_APP_EXTENSION.0, IMAGE_LAUNCH_APP_EXTENSION.1
            ),
        ),
    ];
    for (key, value) in changes {
        keys.retain(|(k, _)| k != key);
        if let Some(value) = value {
            keys.push(((*key).to_owned(), (*value).to_owned()));
        }
    }
    let mut text = format!("[Application]\nname={app_id}\n\n[Instance]\n");
    for (key, value) in keys {
        text.push_str(&format!("{key}={value}\n"));
    }
    text
}

// ---- the gate ----

/// Which guests a door serves. A temporary guest's data ends with it; a kept profile with the guest
/// role has saves and settings like any other.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Guests {
    /// Neither kind.
    Refused,
    /// A kept profile with the guest role; no temporary guest.
    Kept,
}

/// What one manager door asks of a caller beside what every one does.
#[derive(Debug, Clone, Copy)]
pub struct Door {
    /// Its capability (`capabilities.rs`), which is also its word in the admission list.
    pub capability: &'static str,
    pub guests: Guests,
}

/// Is the identified caller `who` admitted to `asks`, for what only an admin may do when `admin_only`?
/// Everything of the gate but the identity and its rate, which a signal at send time does not
/// spend ([`recipients`]). The order is the module's.
pub fn admits(
    door: &Platform,
    who: &Identity,
    asks: &Door,
    admin_only: bool,
) -> Result<(), Status> {
    if who.profile != door.active() {
        return Err(Status::NotAllowed);
    }
    if !door.is_manager_app(&who.app_id, asks.capability) || !launched_from_image(door, who) {
        return Err(Status::NotAllowed);
    }
    // Before the key: with its default allow a guest would pass it.
    let refused = match asks.guests {
        Guests::Refused => door.plays_as_guest(&who.profile),
        Guests::Kept => door.is_guest(&who.profile),
    };
    if refused {
        return Err(Status::NotAllowed);
    }
    if door.use_states(who, &[asks.capability])?[0] != State::Allow {
        return Err(Status::NotAllowed);
    }
    if admin_only && !door.is_admin(&who.profile) {
        return Err(Status::NotAllowed);
    }
    Ok(())
}

/// Is the caller admitted to `asks`: its identity and rate (the active profile only), then
/// [`admits`].
pub fn admit(
    door: &mut Platform,
    caller: &Caller<'_>,
    asks: &Door,
    admin_only: bool,
    now: Instant,
) -> Result<Identity, Status> {
    let who = door.identify_caller(caller, Gate::ActiveProfile, now)?;
    admits(door, &who, asks, admin_only)?;
    Ok(who)
}

/// The gate, then `check` on the door with who called (the arguments, a seat), under the core's
/// lock; never across the call of another service that follows.
pub fn begin<T>(
    core: &Mutex<Platform>,
    caller: &Caller<'_>,
    asks: &Door,
    admin_only: bool,
    now: Instant,
    check: impl FnOnce(&mut Platform, &Identity) -> Result<T, Status>,
) -> Result<T, Status> {
    with(core, |door| {
        let who = admit(door, caller, asks, admin_only, now)?;
        check(door, &who)
    })
    .ok_or(Status::Failed)?
}

/// A connection a manager door's signal goes to: its unique name and its profile.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Recipient {
    pub name: String,
    pub profile: String,
}

/// Who a signal of the door `asks` goes to now: every connection registered for its lifecycle events
/// (`Lifecycle.Register`, the opt-in) whose instance passes the gate again ([`admits`], the rate
/// aside). An app that is not listed, or whose launch has ended, costs no permission read.
pub fn recipients(door: &mut Platform, asks: &Door) -> Vec<Recipient> {
    let names = crate::lifecycle::registered(door);
    names
        .into_iter()
        .filter_map(|name| {
            let who = door.identity_of(&name)?;
            if !door.is_manager_app(&who.app_id, asks.capability)
                || admits(door, who, asks, false).is_err()
            {
                return None;
            }
            let profile = who.profile.clone();
            Some(Recipient { name, profile })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const ROMS: &str = "org.ruyaos.RomManager";
    const SAVES: &str = "org.ruyaos.Saves";

    /// Each app has its one door. A line that is not exactly an app id and a door that exists, or an app named
    /// a second time, fails the whole file.
    #[test]
    fn the_admission_file_gives_each_app_one_door_and_fails_closed() {
        let text = "# first-party\n\norg.ruyaos.RomManager roms.manage\n  org.ruyaos.Saves\tsaves.manage  \n";
        let apps = ManagerApps::parse(text).expect("parses");
        let listed: Vec<_> = apps.iter().collect();
        assert_eq!(listed, [(ROMS, ROMS_MANAGE), (SAVES, SAVES_MANAGE)]);
        for (app, door, admitted) in [
            (ROMS, ROMS_MANAGE, true),
            (ROMS, SAVES_MANAGE, false),
            (SAVES, SAVES_MANAGE, true),
            (SAVES, ROMS_MANAGE, false),
            ("org.example.Racer", ROMS_MANAGE, false),
            (ROMS, "lifecycle", false),
        ] {
            assert_eq!(apps.admits(app, door), admitted, "{app} {door}");
        }
        let good = "org.ruyaos.RomManager roms.manage\n";
        for bad in [
            "org.ruyaos.Saves",
            "/usr/bin/x saves.manage",
            "Saves saves.manage",
            "org.ruyaos.Saves lifecycle",
            "org.ruyaos.Saves roms.all",
            "org.ruyaos.Saves Saves.manage",
            "org.ruyaos.Saves saves.manage # inline",
            "org.ruyaos.Saves roms.manage saves.manage",
            "org.ruyaos.RomManager saves.manage",
            "org.ruyaos.RomManager roms.manage",
        ] {
            let file = format!("{good}{bad}\n");
            assert!(ManagerApps::parse(&file).is_err(), "{bad:?} passed");
        }
        let dir = tempfile::tempdir().expect("temp dir");
        let file = dir.path().join("apps");
        assert!(ManagerApps::read(&file).is_err(), "a missing file");
        std::fs::write(&file, text).expect("writes");
        assert_eq!(ManagerApps::read(&file), Ok(apps));
    }

    /// Every door's word is its capability, so the list and the permissions speak of the same thing.
    #[test]
    fn every_door_is_a_capability() {
        for door in DOORS {
            let family = crate::capabilities::family(door).expect("a capability");
            assert_eq!(family.key, door);
        }
    }

    /// The image's own file (one source: the developer mock reads it too) parses and names first-party apps
    /// only (owner 2026-11-29; 10-stores 3.2 keeps `org.ruyaos.*` out of third-party stores).
    #[test]
    fn the_images_admission_file_gives_two_first_party_apps_their_doors() {
        let file = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../image/rootfs/usr/share/ruyaos/platform/manager-apps");
        let apps = ManagerApps::read(&file).expect("the image's file parses");
        let listed: Vec<_> = apps.iter().collect();
        assert_eq!(listed, [(ROMS, ROMS_MANAGE), (SAVES, SAVES_MANAGE)]);
    }
}
