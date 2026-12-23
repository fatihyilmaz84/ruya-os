//! Which apps are installed, in which build and by whom (`Library1.InstalledApps`, ADR-064 point
//! 3): what a stored permission or Play with choice is compared with.
//!
//! Read from the installations' own files each time, so a deployment made just before the question
//! is in the answer, and all of it or none: an app that is missing from an incomplete list would
//! look removed, and its choices would be deleted. One app whose own folder cannot be read (Flatpak
//! is changing it, or was stopped by a power cut, which may stay so) is in the list without a build,
//! and the others are not held up by it. An app's commit, origin and `trust.json` come
//! through one open folder, its deployment's, so they are of one build. Below an installation
//! only Flatpak's own two links are followed (`current`, `active`), each read and checked here.

use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsStr;
use std::io::{self, BufReader, ErrorKind};
use std::path::{Component, Path, PathBuf};
use std::sync::Mutex;

use ruya_flatpak::installation::read_origin;
use ruya_flatpak::maker::{maker, Build, Remotes};
use ruya_flatpak::{installation_for, valid_app_id, valid_checksum, Installation};
use ruya_fs::{Dir, Kind};

use crate::play;

/// More apps than this in one installation are not read, and the answer is not "ok".
pub const MAX_APPS: usize = 4096;
/// The most bytes of `trust.json` (one line of a few short strings).
const MAX_TRUST_BYTES: u64 = 4096;

/// An installed app: a row of `InstalledApps`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct App {
    pub id: String,
    pub installation: Installation,
    /// `None`: it cannot be told now.
    pub build: Option<Build>,
}

/// The builds of some installed apps, by app id; one whose build cannot be told now is not there.
pub type Builds = BTreeMap<String, Build>;

/// Reads the two installations, and says in the log what of them stops or starts being readable.
pub struct Installed {
    system: PathBuf,
    image: PathBuf,
    /// What the last read could not read: why it failed, or its apps without a build.
    faults: Mutex<Vec<String>>,
}

impl Installed {
    pub fn new(system: &Path, image: &Path) -> Installed {
        Installed {
            system: system.to_owned(),
            image: image.to_owned(),
            faults: Mutex::default(),
        }
    }

    /// Every installed app, by id, each in the installation it is run from (`installation_for`):
    /// an app under the other one's kind of id is never started. `None` when an installation, its
    /// `app` folder or its `repo/config` could not be read. File I/O: not for the executor.
    pub fn read(&self) -> Option<Vec<App>> {
        let mut faults = Vec::new();
        let read = apps_in(Installation::System, &self.system, &mut faults).and_then(|mut apps| {
            apps.extend(apps_in(Installation::Image, &self.image, &mut faults)?);
            apps.sort_by(|a, b| a.id.cmp(&b.id));
            Ok(apps)
        });
        let read = read.map_err(|why| faults = vec![format!("no list of installed apps: {why}")]);
        if let Ok(mut last) = self.faults.lock() {
            if *last != faults {
                for fault in &faults {
                    eprintln!("ruya-library: {fault}");
                }
                if faults.is_empty() {
                    eprintln!("ruya-library: the installed apps are readable again");
                }
                *last = faults;
            }
        }
        read.ok()
    }

    /// The builds of `apps` as they are deployed now, for an answer about these few. Nothing is
    /// logged: what cannot be read is a fault of the watch's `read` too. File I/O.
    pub fn builds(&self, apps: &BTreeSet<String>) -> Builds {
        let mut builds = Builds::new();
        for (installation, root) in [
            (Installation::System, &self.system),
            (Installation::Image, &self.image),
        ] {
            let mut here = apps
                .iter()
                .filter(|id| valid_app_id(id) && installation_for(id) == installation)
                .peekable();
            if here.peek().is_none() {
                continue;
            }
            let Ok((remotes, Some(folder))) = open(installation, root) else {
                continue;
            };
            builds.extend(here.filter_map(|id| {
                let build = build_of(&folder, id, installation, &remotes).ok()??;
                Some((id.clone(), build))
            }));
        }
        builds
    }
}

/// Decides when `InstalledAppsChanged` is sent: when a good read differs from the last one that
/// was announced. The first good read is announced too, for a client that asked before it.
#[derive(Default)]
pub struct Announcer {
    told: Option<Vec<App>>,
    /// The last read told everything: nothing to do until the installation changes.
    settled: bool,
}

impl Announcer {
    /// Are the installations to be read on this tick? `changed`: something happened since the last
    /// one. A read that failed or left an app without a build is tried again on the next tick (a
    /// reinstall of the same commit ends as it began, so nothing would ask again).
    pub fn due(&self, changed: bool) -> bool {
        changed || !self.settled
    }

    /// `apps` is what [`Installed::read`] answered. True: it is news, send the signal.
    pub fn heard(&mut self, apps: Option<&[App]>) -> bool {
        self.settled = apps.is_some_and(|apps| apps.iter().all(|app| app.build.is_some()));
        let Some(apps) = apps else {
            return false;
        };
        let news = self.told.as_deref() != Some(apps);
        self.told = Some(apps.to_vec());
        news
    }
}

/// `what`: `err`, as the one kind of fault of this file.
fn fault(what: impl std::fmt::Display) -> impl Fn(io::Error) -> String {
    move |err| format!("{what}: {err}")
}

/// `None` for something that is not there; every other error stays one.
fn found<T>(read: io::Result<T>) -> io::Result<Option<T>> {
    match read {
        Ok(value) => Ok(Some(value)),
        Err(err) if err.kind() == ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err),
    }
}

/// The remotes of `installation` at `root` and its `app` folder, `None` when no app was ever
/// installed.
fn open(installation: Installation, root: &Path) -> Result<(Remotes, Option<Dir>), String> {
    let shown = root.display();
    let dir = Dir::open(root).map_err(fault(&shown))?;
    // The image's apps are the image's whatever its repository says.
    let remotes = match installation {
        Installation::Image => Remotes::default(),
        Installation::System => dir
            .open_file(Path::new("repo/config"))
            .and_then(|config| Remotes::read(BufReader::new(config)))
            .map_err(fault(format!("{shown}/repo/config")))?,
    };
    let apps = found(dir.walk(Path::new("app"))).map_err(fault(format!("{shown}/app")))?;
    Ok((remotes, apps))
}

/// The apps of `installation` at `root`; `faults` gets why one of them has no build.
fn apps_in(
    installation: Installation,
    root: &Path,
    faults: &mut Vec<String>,
) -> Result<Vec<App>, String> {
    let shown = root.display();
    let (remotes, Some(apps)) = open(installation, root)? else {
        return Ok(Vec::new());
    };
    let names = apps
        .list(Path::new(""), MAX_APPS, &|| false)
        .map_err(fault(format!("{shown}/app")))?;
    if names.truncated {
        return Err(format!("{shown}/app holds more than {MAX_APPS} entries"));
    }
    let mut out = Vec::new();
    for id in names.names {
        if !valid_app_id(&id) || installation_for(&id) != installation {
            continue;
        }
        let build = match build_of(&apps, &id, installation, &remotes) {
            Ok(None) => continue,
            Ok(build) => build,
            Err(err) => {
                faults.push(format!(
                    "the build of {id} cannot be told: {shown}/app/{id}: {err}"
                ));
                None
            }
        };
        out.push(App {
            id,
            installation,
            build,
        });
    }
    Ok(out)
}

/// The deployed build of app `id`; `None` when it is not installed.
fn build_of(
    apps: &Dir,
    id: &str,
    installation: Installation,
    remotes: &Remotes,
) -> io::Result<Option<Build>> {
    let Some((commit, deployment)) = deployed(apps, id)? else {
        return Ok(None);
    };
    let origin = read_origin(deployment.open_file(Path::new("deploy"))?)?
        .ok_or_else(|| io::Error::other("deploy names no origin"))?;
    let maker = maker(installation, &origin, remotes, || claim(&deployment));
    Ok(Some(Build { commit, maker }))
}

/// The commit and the open deployment folder of app `id`, as Flatpak runs it: the active commit of
/// the branch that is `current`. `None` when it is not installed: what an uninstall leaves behind
/// holds no active commit. An error while Flatpak works on it (a reinstall takes the active
/// deployment away before it makes the new one, and makes `current` anew after it), and for what
/// it leaves half done when it is stopped there.
fn deployed(apps: &Dir, id: &str) -> io::Result<Option<(String, Dir)>> {
    if apps.kind(Path::new(id))? != Some(Kind::Dir) {
        return Ok(None);
    }
    let app = apps.walk(Path::new(id))?;
    let Some(current) = found(app.read_link(Path::new("current")))? else {
        return match has_active(&app)? {
            true => Err(half_changed("it has no current branch")),
            false => Ok(None),
        };
    };
    let current = plain(&current, 2).ok_or_else(|| odd("current", &current))?;
    let Some(branch) = found(app.walk(&current))? else {
        return Ok(None);
    };
    let Some(active) = found(branch.read_link(Path::new("active")))? else {
        return Err(half_changed("it has no active commit"));
    };
    let commit = plain(&active, 1)
        .and_then(|c| Some(c.to_str()?.to_owned()))
        .filter(|c| valid_checksum(c))
        .ok_or_else(|| odd("active", &active))?;
    let deployment = branch.walk(Path::new(&commit))?;
    Ok(Some((commit, deployment)))
}

/// Does any branch of the app have an active commit?
fn has_active(app: &Dir) -> io::Result<bool> {
    let folders = |dir: &Dir| -> io::Result<Vec<Dir>> {
        let entries = dir.entries(Path::new(""))?;
        entries
            .iter()
            .filter(|(_, kind)| *kind == Kind::Dir)
            .map(|(name, _)| dir.walk(Path::new(name)))
            .collect()
    };
    for arch in folders(app)? {
        for branch in folders(&arch)? {
            if branch.kind(Path::new("active"))?.is_some() {
                return Ok(true);
            }
        }
    }
    Ok(false)
}

/// `target` as `parts` plain names below the link's folder; `None` for a link anywhere else.
fn plain(target: &Path, parts: usize) -> Option<PathBuf> {
    let names: Option<Vec<&OsStr>> = target
        .components()
        .map(|c| match c {
            Component::Normal(name) => Some(name),
            _ => None,
        })
        .collect();
    names
        .filter(|names| names.len() == parts)
        .map(|names| names.iter().collect())
}

fn half_changed(why: &str) -> io::Error {
    io::Error::other(format!("{why}, Flatpak is changing it or was stopped"))
}

fn odd(link: &str, target: &Path) -> io::Error {
    io::Error::other(format!(
        "{link} is a link to {:?}",
        target.display().to_string()
    ))
}

/// The claim in the `trust.json` ruya-play wrote into the deployment; `None` for an unsigned
/// `.play` and for a file that is missing or no trust record.
fn claim(deployment: &Dir) -> Option<String> {
    let path = Path::new("files").join(play::TRUST_FILE);
    let bytes = deployment.read(&path, MAX_TRUST_BYTES).ok()?;
    let record = play::trust_record(serde_json::from_slice(&bytes).ok()?)?;
    Some(record.get("claim")?.as_str()?.to_owned())
}
