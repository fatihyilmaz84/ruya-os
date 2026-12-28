//! The importer's side effects, as traits (the `ruya-store` `Flatpak` and `ruya-session`
//! `ProfileDirectory` pattern). Real implementations that need nothing from RUY-100 live next to
//! them ([`crate::core::opener::DiskOpener`], [`RuyaPlayArt`], [`SystemClock`],
//! [`ImageBlocklist`], [`StatvfsFreeSpace`] on Unix); the fakes are in [`crate::core::fakes`].
//! The Flatpak-backed [`Commit`] is RUY-829's. Everything that reads package bytes runs behind
//! [`Helper`] (RUY-828): [`crate::core::helper::InProcessHelper`] in tests and on Windows,
//! [`crate::core::systemd_run::SystemdRunHelper`] on the console.

use crate::core::helper::Request;
use crate::core::status::Phase;
use ruya_play_art::{Slot, SlotResult};
use ruya_play_format::manifest::Manifest;
use ruya_play_format::{Problem, Source};
use ruya_play_trust::time::UnixSeconds;
use ruya_play_trust::{Assessment, IdRecord, Signatures, StoreKeys, Tier, TrustStore};
use ruya_systems::Systems;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;

pub use crate::core::installed::InstalledBuilds;

/// Why a package path cannot be opened.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OpenError {
    /// Nothing is there (the drive went away): `unknown-source` for `Inspect`, `failed` with
    /// `source.missing` for a job. A path the service saw before and after the run is not
    /// missing: it is `source.unreadable` (the open was denied).
    Missing,
    /// It is there but it is not a package the format can read (`zip.not_a_zip`, ...).
    Problems(Vec<Problem>),
}

/// Opens the package at a path: a folder or a `.play.zip`.
pub trait Opener: Send + Sync {
    /// The package at `path`.
    fn open(&self, path: &Path) -> Result<Box<dyn Source + '_>, OpenError>;
}

/// Free space where the staging directory lives.
pub trait FreeSpace: Send + Sync {
    /// Bytes still available to the importer in `dir`.
    fn available(&self, dir: &Path) -> io::Result<u64>;
}

/// The art and video vetting (`ruya_play_art::vet`).
pub trait ArtVetter: Send + Sync {
    /// Vet each `(slot, path)` into `out_dir`.
    fn vet(&self, inputs: &[(Slot, PathBuf)], out_dir: &Path) -> Vec<SlotResult>;
}

/// The console's clock.
pub trait Clock: Send + Sync {
    /// Seconds since 1970 (UTC).
    fn now(&self) -> UnixSeconds;
}

/// One instance `Session1.ListRunning` lists: the part of its record the running-app guard reads.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RunningApp {
    /// The opaque instance name (for the log line only).
    pub instance: String,
    /// Its Flatpak application id (a Steam child's: Steam's).
    pub app_id: String,
}

/// The app instances that run now, in any profile and any state (`starting`, `running`,
/// `stopping`, frozen or not): `org.ruyaos.Session1.ListRunning` on the console (05 §11, RUY-1265).
/// `Err` when the answer cannot be had or read (Session1 is away, a malformed record): the guard
/// then fails closed, it never reads that as "nothing runs".
pub trait RunningApps: Send + Sync {
    /// Every instance listed now.
    fn list(&self) -> Result<Vec<RunningApp>, String>;
}

/// The instance of `apps` that runs the app `play.<id>`, if any: its `app_id` compared without
/// letter case, the rule job ids follow (`play.x` never matches `play.x2`). A Steam child carries
/// Steam's app id, so it matches only Steam.
pub fn running_instance<'a>(apps: &'a [RunningApp], id: &str) -> Option<&'a RunningApp> {
    let app = crate::service::commit::app_id(id);
    apps.iter().find(|a| a.app_id.eq_ignore_ascii_case(&app))
}

/// The store blocklist (05 §9.2): the image's copy and a verified download, if any.
pub trait Blocklists: Send + Sync {
    /// The image's file, `None` when it is missing or unreadable (installs are then refused).
    fn image(&self) -> Option<Vec<u8>>;
    /// A downloaded copy and its signature, when one was fetched (later work: always `None` now).
    fn downloaded(&self) -> Option<(Vec<u8>, Vec<u8>)>;
}

/// Everything the commit step gets: a verified staged tree and what was learnt about it.
pub struct CommitRequest<'a> {
    /// The job.
    pub job: &'a str,
    /// The package tree exactly as `play.files` lists it (files 0644/0755, links recreated).
    pub tree: &'a Path,
    /// The vetted art (`ruya-play-art`'s canonical files).
    pub art: &'a Path,
    /// `play.json`, `play.files`, `play.sig` and `store.sig` as they were verified.
    pub meta: &'a Path,
    /// The validated manifest.
    pub manifest: &'a Manifest,
    /// The package's tier.
    pub tier: Tier,
    /// Its requests under the tier's ceiling (the gate RUY-102 applies).
    pub assessment: &'a Assessment,
    /// The verified signatures.
    pub signatures: &'a Signatures,
    /// The id's key record as this install leaves it (`None`: unsigned); its claim goes into the
    /// app's trust record.
    pub record: Option<&'a IdRecord>,
}

/// A failed commit.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CommitError {
    /// The target filesystem is full: `disk-full`.
    NoSpace(String),
    /// Flatpak could not reach the remote while installing the app's platform (05 §7.1,
    /// RUY-1004): `offline`, `platform.offline`. The platform needs the network once, until the
    /// offline runtime set exists (05 §6.4).
    NoNetwork(String),
    /// Anything else: `failed`, `commit.failed`.
    Failed(String),
}

/// Turns a verified staged tree into the installed app (RUY-100: the OSTree commit and the
/// Store's Flatpak transaction). It is called after the point of no return: `Cancel` answers
/// `too-late` from here on. `progress` takes the phase (`committing`, then `installing`) and a
/// fraction 0.0-1.0 of it.
pub trait Commit: Send + Sync {
    /// Commit `request`.
    fn commit(
        &self,
        request: &CommitRequest<'_>,
        progress: &mut dyn FnMut(Phase, f32),
    ) -> Result<(), CommitError>;

    /// Commit an installed app again with the metadata generated now (ADR-038, the start-up
    /// reconcile): the same layout of the generated parts, signing and install as [`Self::commit`],
    /// over a copy of the deployed `/app`.
    fn recommit(&self, request: &RecommitRequest<'_>) -> Result<(), CommitError>;

    /// Uninstall the installed app `play.<id>` (RUY-816, `Play1.Remove`) with the same Flatpak
    /// runner, then reset its permission override and drop its builds from the repository (the
    /// installed one and a kept one, RUY-1245; failures of these are logged, not errors). The
    /// player's data stays. The caller checked that the app is ours.
    fn uninstall(&self, id: &str) -> Result<(), CommitError>;

    /// Keep the build of `play.<id>` deployed now as the one a rollback brings back (RUY-1245):
    /// it replaces a build kept before, and the repository keeps nothing else of the app (a
    /// failed clean-up of the rest is logged, not an error). Called by an update before its
    /// commit; a re-commit never calls it. `Ok(false)`: the repo no longer holds the deployed
    /// commit (no ref named it, and a prune took it), so nothing is kept and the update goes on
    /// without a rollback to offer, rather than being blocked.
    fn keep_previous(&self, id: &str) -> Result<bool, CommitError>;

    /// The bytes of the file `name` (a root file such as `play.json`) of the kept build's `/app`.
    fn previous_file(&self, id: &str, name: &str) -> Result<Vec<u8>, CommitError>;

    /// Check the kept build's `/app` out into `dest`, a folder that does not exist yet: plain
    /// copies, never links into the repository (the re-commit writes into them).
    fn check_out_previous(&self, id: &str, dest: &Path) -> Result<(), CommitError>;

    /// Forget the kept build (after a rollback).
    fn drop_previous(&self, id: &str) -> Result<(), CommitError>;

    /// Drop from the repository the builds of every app `deployed` answers `false` for (RUY-2423:
    /// what a Remove or a failed install that was cut off left behind), and finish a prune that
    /// was cut. Returns the refs deleted. With nothing to do: one listing, no prune.
    fn clean_repo(&self, deployed: &dyn Fn(&str) -> bool) -> Result<Vec<String>, CommitError>;
}

/// What a re-commit gets: a staged copy of an installed app's deployed `/app` folder (made
/// through the folder the origin check opened, `core::reconcile::open_ours`; the commit may move
/// and change it) and what its metadata is generated from, read back from that app
/// (`core::reconcile::installed_app`).
pub struct RecommitRequest<'a> {
    /// The copy of the deployed `files/` folder, alone in its staging folder.
    pub files: &'a Path,
    /// The installed app's manifest.
    pub manifest: &'a Manifest,
    /// Its requests under its tier's ceiling.
    pub assessment: &'a Assessment,
}

/// A point in the pipeline, for tests that act between two steps (a cancel, a planted link).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Step<'a> {
    /// The checks passed; nothing is written yet.
    BeforeUnpack,
    /// The staging directory exists (empty `tree/`).
    StagingCreated {
        /// The job's staging directory.
        dir: &'a Path,
    },
    /// Part of a file was written.
    Chunk {
        /// Package path.
        path: &'a str,
        /// Bytes of it written so far.
        done: u64,
    },
    /// One table entry is in place.
    Written {
        /// Package path.
        path: &'a str,
    },
    /// Every table entry is in place.
    Unpacked,
    /// The art slot is about to be vetted.
    ArtSlot {
        /// `icon`, `screenshot-0`, ...
        slot: String,
    },
    /// The commit step is about to start (the point of no return is passed).
    Committing,
    /// A rollback's commit is done; the kept build is not forgotten yet (RUY-1245).
    Committed,
}

/// Observes [`Step`]s. The default does nothing; tests use [`crate::core::fakes::FnHooks`].
pub trait Hooks: Send + Sync {
    /// Called at `step` of `job`.
    fn step(&self, job: &str, step: &Step<'_>);
}

/// How a helper run ended, as the service sees the process.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Exit {
    /// The helper exited with this code (0: it finished; its last line says how).
    Code(i32),
    /// The service stopped it (a cancel, or a line that broke the contract), or it was killed
    /// (memory or time limit).
    Stopped,
    /// It could not be started or waited for.
    Lost(String),
}

/// Runs the unprivileged helper for one request (05 §7.3, RUY-828): it opens the package, inspects
/// it and, for an install, unpacks, verifies and vets the art into `request.staging`, and writes
/// its JSON Lines ([`crate::core::helper::Line`]) to `on_output` as they come. `on_output` returns
/// false when the service wants the helper stopped (a line that broke the contract). `cancel` is
/// the job's cancel flag: once it is set the helper is stopped or stops itself.
pub trait Helper: Send + Sync {
    /// Run `request` to its end.
    fn run(
        &self,
        request: &Request,
        cancel: &AtomicBool,
        on_output: &mut dyn FnMut(&[u8]) -> bool,
    ) -> Exit;

    /// Stop the running helper of `job` (the default does nothing: an in-process helper reads the
    /// cancel flag itself).
    fn stop(&self, _job: &str) {}

    /// Remove what helpers of a previous run left outside the importer's folders (at start).
    fn clear(&self) -> io::Result<()> {
        Ok(())
    }
}

impl<T: Helper + ?Sized> Helper for std::sync::Arc<T> {
    fn run(
        &self,
        request: &Request,
        cancel: &AtomicBool,
        on_output: &mut dyn FnMut(&[u8]) -> bool,
    ) -> Exit {
        (**self).run(request, cancel, on_output)
    }
    fn stop(&self, job: &str) {
        (**self).stop(job)
    }
    fn clear(&self) -> io::Result<()> {
        (**self).clear()
    }
}

/// Everything the importer needs from outside. The service side never opens a package: the
/// opener and the art step belong to the helper ([`crate::core::helper::HelperDeps`]).
pub struct Deps {
    /// Runs the unprivileged helper.
    pub helper: Box<dyn Helper>,
    /// Free space in staging.
    pub free_space: Box<dyn FreeSpace>,
    /// The commit step.
    pub commit: Box<dyn Commit>,
    /// The clock.
    pub clock: Box<dyn Clock>,
    /// The blocklist.
    pub blocklists: Box<dyn Blocklists>,
    /// The pinned store keys.
    pub store_keys: StoreKeys,
    /// Key records and developer mode (`/var/lib/ruya-play/trust.json`).
    pub trust: Box<dyn TrustStore + Send>,
    /// The builds installed per id.
    pub installed: Box<dyn InstalledBuilds + Send>,
    /// The apps that run now (the guard of Install, Remove and Rollback).
    pub running: Box<dyn RunningApps>,
    /// Step observers.
    pub hooks: Box<dyn Hooks>,
    /// The systems the console's ROM collection knows (`systems.toml`, read once at start):
    /// a package whose `requires.rom` names another is refused (`requires.system_unknown`).
    /// `None` when the file could not be read: every such package is refused.
    pub systems: Option<Systems>,
}

/// The real art step: `ruya_play_art::vet`.
#[derive(Debug, Default, Clone, Copy)]
pub struct RuyaPlayArt;

impl ArtVetter for RuyaPlayArt {
    fn vet(&self, inputs: &[(Slot, PathBuf)], out_dir: &Path) -> Vec<SlotResult> {
        ruya_play_art::vet(inputs, out_dir)
    }
}

/// The system clock.
#[derive(Debug, Default, Clone, Copy)]
pub struct SystemClock;

impl Clock for SystemClock {
    fn now(&self) -> UnixSeconds {
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
    }
}

/// The image's blocklist file, read with a size bound (no download yet).
#[derive(Debug, Clone)]
pub struct ImageBlocklist {
    /// Normally [`ruya_play_trust::revocation::IMAGE_BLOCKLIST_PATH`].
    pub path: PathBuf,
}

impl Blocklists for ImageBlocklist {
    fn image(&self) -> Option<Vec<u8>> {
        use std::io::Read;
        let limit = ruya_play_trust::revocation::MAX_BLOCKLIST_BYTES as u64;
        let mut bytes = Vec::new();
        std::fs::File::open(&self.path)
            .ok()?
            .take(limit + 1)
            .read_to_end(&mut bytes)
            .ok()?;
        // One byte over the limit makes the parser refuse it: fail closed.
        Some(bytes)
    }

    fn downloaded(&self) -> Option<(Vec<u8>, Vec<u8>)> {
        None
    }
}

/// Free space from `statvfs` of the staging directory.
#[cfg(unix)]
#[derive(Debug, Default, Clone, Copy)]
pub struct StatvfsFreeSpace;

#[cfg(unix)]
impl FreeSpace for StatvfsFreeSpace {
    fn available(&self, dir: &Path) -> io::Result<u64> {
        crate::core::staging::Dir::open_root(dir)?.free_bytes()
    }
}

/// No observer.
#[derive(Debug, Default, Clone, Copy)]
pub struct NoHooks;

impl Hooks for NoHooks {
    fn step(&self, _job: &str, _step: &Step<'_>) {}
}

// A shared handle works wherever the thing does (tests keep one to look at a fake afterwards).
impl<T: Opener + ?Sized> Opener for std::sync::Arc<T> {
    fn open(&self, path: &Path) -> Result<Box<dyn Source + '_>, OpenError> {
        (**self).open(path)
    }
}

impl<T: FreeSpace + ?Sized> FreeSpace for std::sync::Arc<T> {
    fn available(&self, dir: &Path) -> io::Result<u64> {
        (**self).available(dir)
    }
}

impl<T: ArtVetter + ?Sized> ArtVetter for std::sync::Arc<T> {
    fn vet(&self, inputs: &[(Slot, PathBuf)], out_dir: &Path) -> Vec<SlotResult> {
        (**self).vet(inputs, out_dir)
    }
}

impl<T: Commit + ?Sized> Commit for std::sync::Arc<T> {
    fn commit(
        &self,
        request: &CommitRequest<'_>,
        progress: &mut dyn FnMut(Phase, f32),
    ) -> Result<(), CommitError> {
        (**self).commit(request, progress)
    }
    fn recommit(&self, request: &RecommitRequest<'_>) -> Result<(), CommitError> {
        (**self).recommit(request)
    }
    fn uninstall(&self, id: &str) -> Result<(), CommitError> {
        (**self).uninstall(id)
    }
    fn keep_previous(&self, id: &str) -> Result<bool, CommitError> {
        (**self).keep_previous(id)
    }
    fn previous_file(&self, id: &str, name: &str) -> Result<Vec<u8>, CommitError> {
        (**self).previous_file(id, name)
    }
    fn check_out_previous(&self, id: &str, dest: &Path) -> Result<(), CommitError> {
        (**self).check_out_previous(id, dest)
    }
    fn drop_previous(&self, id: &str) -> Result<(), CommitError> {
        (**self).drop_previous(id)
    }
    fn clean_repo(&self, deployed: &dyn Fn(&str) -> bool) -> Result<Vec<String>, CommitError> {
        (**self).clean_repo(deployed)
    }
}

impl<T: Clock + ?Sized> Clock for std::sync::Arc<T> {
    fn now(&self) -> UnixSeconds {
        (**self).now()
    }
}

impl<T: RunningApps + ?Sized> RunningApps for std::sync::Arc<T> {
    fn list(&self) -> Result<Vec<RunningApp>, String> {
        (**self).list()
    }
}

impl<T: Hooks + ?Sized> Hooks for std::sync::Arc<T> {
    fn step(&self, job: &str, step: &Step<'_>) {
        (**self).step(job, step)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn app(instance: &str, app_id: &str) -> RunningApp {
        RunningApp {
            instance: instance.to_string(),
            app_id: app_id.to_string(),
        }
    }

    #[test]
    fn the_running_instance_is_the_play_app_of_the_id_without_letter_case() {
        let apps = [
            app("steam", "com.valvesoftware.Steam"),
            app("child", "com.valvesoftware.Steam"),
            app("x2", "play.com.example.x2"),
            app("other", "org.example.Other"),
            app("mini", "Play.COM.Example.Mini"),
        ];
        assert_eq!(
            running_instance(&apps, "com.example.mini").map(|a| a.instance.as_str()),
            Some("mini")
        );
        assert_eq!(
            running_instance(&apps, "COM.EXAMPLE.MINI").map(|a| a.instance.as_str()),
            Some("mini")
        );
        // play.x never matches play.x2, nor a prefix of it.
        assert!(running_instance(&apps, "com.example.x").is_none());
        assert_eq!(
            running_instance(&apps, "com.example.x2").map(|a| a.instance.as_str()),
            Some("x2")
        );
        // A Steam child carries Steam's app id: it matches no play app, whatever its item.
        assert!(running_instance(&apps, "com.valvesoftware.Steam").is_none());
        // The bare id without the play. prefix is another app.
        assert!(running_instance(&apps, "org.example.Other").is_none());
        assert!(running_instance(&[], "com.example.mini").is_none());
    }
}
