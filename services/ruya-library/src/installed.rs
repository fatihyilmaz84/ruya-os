//! Which apps are installed, in which build and by whom (`Library1.InstalledApps`, ADR-064 point
//! 3): what a stored permission or Play with choice is compared with.
//!
//! Read from the installations' own files each time, so a deployment made just before the question
//! is in the answer, and all of it or none: an app that is missing from an incomplete list would
//! look removed, and its choices would be deleted. An app's commit, origin and `trust.json` come
//! through one open folder, its deployment's, so they are of one build. Below an installation
//! only Flatpak's own two links are followed (`current`, `active`), each read and checked here.

use std::ffi::OsStr;
use std::io::{self, ErrorKind};
use std::path::{Component, Path, PathBuf};
use std::sync::Mutex;

use ruya_flatpak::installation::read_origin;
use ruya_flatpak::maker::{maker, Build, Remotes};
use ruya_flatpak::{installation_for, valid_app_id, valid_checksum, Installation};
use ruya_fs::{Dir, Kind};

use crate::play;

/// More apps than this in one installation are not read, and the answer is not "ok".
const MAX_APPS: usize = 4096;
/// The most bytes of `repo/config` (the reader's own limit).
const MAX_CONFIG_BYTES: u64 = ruya_keyfile::MAX_BYTES as u64;
/// The most bytes of `trust.json` (one line of a few short strings).
const MAX_TRUST_BYTES: u64 = 4096;

/// An installed app: a row of `InstalledApps`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct App {
    pub id: String,
    pub installation: Installation,
    pub build: Build,
}

/// Reads the two installations, and says in the log when they stop or start being readable.
pub struct Installed {
    system: PathBuf,
    image: PathBuf,
    /// Why the last read failed; `None` after a good one.
    fault: Mutex<Option<String>>,
}

impl Installed {
    pub fn new(system: &Path, image: &Path) -> Installed {
        Installed {
            system: system.to_owned(),
            image: image.to_owned(),
            fault: Mutex::new(None),
        }
    }

    /// Every installed app, by id, each in the installation it is run from (`installation_for`):
    /// an app under the other one's kind of id is never started. `None` when anything of it
    /// could not be read, an app Flatpak is changing right now included. File I/O: not for the
    /// executor.
    pub fn read(&self) -> Option<Vec<App>> {
        let read = apps_in(Installation::System, &self.system).and_then(|mut apps| {
            apps.extend(apps_in(Installation::Image, &self.image)?);
            apps.sort_by(|a, b| a.id.cmp(&b.id));
            Ok(apps)
        });
        let fault = read.as_ref().err().cloned();
        if let Ok(mut last) = self.fault.lock() {
            if *last != fault {
                match &fault {
                    Some(why) => {
                        eprintln!("ruya-library: the installed apps are not readable: {why}")
                    }
                    None => eprintln!("ruya-library: the installed apps are readable again"),
                }
                *last = fault;
            }
        }
        read.ok()
    }
}

/// Decides when `InstalledAppsChanged` is sent: when a good read differs from the last one that
/// was announced. The first good read is announced too, for a client that asked before it.
#[derive(Default)]
pub struct Announcer {
    told: Option<Vec<App>>,
    /// The last read was a good one: nothing to do until the installation changes.
    settled: bool,
}

impl Announcer {
    /// A look at the installations, asked for on every tick. `changed`: something happened since the
    /// last one. A read that fails is tried again on the next tick. True: send the signal.
    pub fn look(&mut self, installed: &Installed, changed: bool) -> bool {
        if self.settled && !changed {
            return false;
        }
        let Some(apps) = installed.read() else {
            self.settled = false;
            return false;
        };
        self.settled = true;
        let news = self.told.as_ref() != Some(&apps);
        self.told = Some(apps);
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

fn apps_in(installation: Installation, root: &Path) -> Result<Vec<App>, String> {
    let shown = root.display();
    let dir = Dir::open(root).map_err(fault(&shown))?;
    // The image's apps are the image's whatever its repository says.
    let remotes = match installation {
        Installation::Image => Remotes::default(),
        Installation::System => {
            let config = dir
                .read(Path::new("repo/config"), MAX_CONFIG_BYTES)
                .map_err(fault(format!("{shown}/repo/config")))?;
            Remotes::parse(&String::from_utf8_lossy(&config))
                .map_err(|err| format!("{shown}/repo/config: {err}"))?
        }
    };
    let Some(apps) = found(dir.walk(Path::new("app"))).map_err(fault(format!("{shown}/app")))?
    else {
        return Ok(Vec::new()); // No app was ever installed.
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
        let deployed = deployed(&apps, &id).map_err(|err| format!("{shown}/app/{id}: {err}"))?;
        if let Some((commit, deployment)) = deployed {
            let origin = deployment
                .open_file(Path::new("deploy"))
                .and_then(read_origin)
                .map_err(fault(format!("{shown}/app/{id}: deploy")))?
                .ok_or_else(|| format!("{shown}/app/{id}: deploy names no origin"))?;
            let maker = maker(installation, &origin, &remotes, || claim(&deployment));
            out.push(App {
                id,
                installation,
                build: Build { commit, maker },
            });
        }
    }
    Ok(out)
}

/// The commit and the open deployment folder of app `id`, as Flatpak runs it: the active commit of
/// the branch that is `current`. `None` when it is not installed: what an uninstall leaves behind
/// holds no active commit. An error while Flatpak works on it: a reinstall takes the active
/// deployment away before it makes the new one, and makes `current` anew after it.
fn deployed(apps: &Dir, id: &str) -> io::Result<Option<(String, Dir)>> {
    if apps.kind(Path::new(id))? != Some(Kind::Dir) {
        return Ok(None);
    }
    let app = apps.walk(Path::new(id))?;
    let Some(current) = found(app.read_link(Path::new("current")))? else {
        return match has_active(&app)? {
            true => Err(being_changed("it has no current branch")),
            false => Ok(None),
        };
    };
    let current = plain(&current, 2).ok_or_else(|| odd("current", &current))?;
    let Some(branch) = found(app.walk(&current))? else {
        return Ok(None);
    };
    let Some(active) = found(branch.read_link(Path::new("active")))? else {
        return Err(being_changed("it has no active commit"));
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

fn being_changed(why: &str) -> io::Error {
    io::Error::other(format!("{why}, Flatpak is changing it"))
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
