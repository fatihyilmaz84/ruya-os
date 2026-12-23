//! org.ruyaos.GameData1 on D-Bus. Thin adapter: the rules live in `collection.rs`, `index.rs`,
//! `layout.rs`, `fdrule.rs`, `mover.rs`, `manage.rs`, `settings.rs`, `jobs.rs`, `import.rs`,
//! `volume.rs`, `scan.rs` and `art.rs`; this file converts the filters, the records and the id
//! lists, runs Delete, FixMatch, SetSystem, DeleteArtwork and an import's or a scan's start off the bus's
//! executor, starts an import
//! job's or a scan's thread, and sends `EntriesChanged` (the identification's and an import's too,
//! from their threads: `announce`), `JobChanged` (`announce_job`, paced by `jobs::announcer`),
//! `ImportAvailableChanged` (`announce_import_available`, from the follow of Devices1) and
//! `ScanFinished` (from the scan's thread).

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, RwLockReadGuard};
use std::time::Instant;

use zbus::interface;
use zbus::object_server::SignalEmitter;
use zbus::zvariant::{OwnedValue, Value};

use ruya_ids::ArtRole;

use crate::art::{ArtStore, Tokens};
use crate::collection::{self, Candidate, Collection, Location, Shared, SystemCount};
use crate::fsio::{CollectionDir, StateDir};
use crate::ident::{self, Tables};
use crate::import::{self, HelperRun, ImportArgs, ImportIo};
use crate::index::{Entry, EntryState, Filter, ManageFilter, MAX_PAGE};
use crate::jobs::{Change, Jobs, JOBS_FILE, JOBS_FORMAT, REASON_HELPER};
use crate::manage::{self, Fix};
use crate::missed::Missed;
use crate::open::ViewOpener;
use crate::refusals::NamedProblem;
use crate::scan::{self, HelperScan, Scans, SystemRow, View};
use crate::set_system::{set_system, Kept, Reason};
use crate::settings::{Setting, Settings, SettingsStore};
use crate::status::Status;
use crate::volume::{self, Volume};

pub const BUS_NAME: &str = "org.ruyaos.GameData1";
pub const OBJECT_PATH: &str = "/org/ruyaos/GameData1";

pub type Dict = HashMap<String, OwnedValue>;
/// ScanResult's reply: status, the Scan record, the ScanSystem, ScanIncomplete and ScanProblem
/// records.
pub type ScanResultReply = (String, Dict, Vec<Dict>, Vec<Dict>, Vec<Dict>);

/// The bytes free on the collection's file system, for ListLocations' `free`.
pub use crate::fsio::FreeBytes;

/// The most ids one `EntriesChanged` carries across its three arrays (ADR-048 A12.2 point 5): a
/// change of more is sent with all three empty, "list again" (a follower reads pages of
/// `MAX_PAGE`).
pub const MAX_SIGNAL_IDS: usize = MAX_PAGE;

/// The folders Delete, FixMatch and SetSystem write: the collection (`/var/lib/ruyaos/roms`) and the
/// service's state with the index and `pending.json` (`/var/lib/ruyaos/gamedata`); each call opens
/// them (`CollectionDir`, `StateDir`: no link followed). And the box art (`art.rs`): its folder
/// (`/var/lib/ruyaos/romart`, which Delete, FixMatch, SetSystem and DeleteArtwork write) and its read-only
/// view (`/run/ruya-gamedata/art`, which OpenArt opens through).
#[derive(Debug, Clone)]
pub struct Folders {
    pub collection: PathBuf,
    pub state: PathBuf,
    pub art: PathBuf,
    pub art_view: PathBuf,
}

impl Folders {
    /// Run `change` on the opened folders; `Failed` (logged) when either does not open.
    fn change<T>(
        &self,
        what: &str,
        change: impl FnOnce(&mut CollectionDir, &mut StateDir) -> Result<T, Status>,
    ) -> Result<T, Status> {
        let opened = CollectionDir::open(&self.collection)
            .and_then(|fs| StateDir::open(&self.state).map(|store| (fs, store)));
        match opened {
            Ok((mut fs, mut store)) => change(&mut fs, &mut store),
            Err(e) => {
                eprintln!("ruya-gamedata: {what}: the collection or its state does not open: {e}");
                Err(Status::Failed)
            }
        }
    }
}

/// Where an import finds what it needs: the shell's media folder (`volume::MEDIA_DIR`), the
/// staging folder (`fsio::STAGE_DIR`) and the import helper's socket
/// (`ruya_romimport_wire::wire::SOCKET`); `main.rs` reads overrides from the environment.
#[derive(Debug, Clone)]
pub struct ImportPlaces {
    pub media: PathBuf,
    pub stage: PathBuf,
    pub socket: PathBuf,
}

impl Default for ImportPlaces {
    fn default() -> ImportPlaces {
        ImportPlaces {
            media: PathBuf::from(volume::MEDIA_DIR),
            stage: PathBuf::from(crate::fsio::STAGE_DIR),
            socket: PathBuf::from(ruya_romimport_wire::wire::SOCKET),
        }
    }
}

/// The job record GameData1 serves (`ruya_jobs::record::Dict`: sorted keys).
pub type JobDict = ruya_jobs::record::Dict;

/// Unix seconds now.
pub fn now_secs() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
        .unwrap_or(0)
}

/// The three arrays `EntriesChanged` carries for a change (ADR-048 A12.2 point 5): `None` when
/// nothing changed (no signal); all three empty when more than `MAX_SIGNAL_IDS` ids changed (the
/// reader lists again); else the ids as they are.
pub fn signal_ids(
    added: &[String],
    removed: &[String],
    changed: &[String],
) -> Option<[Vec<String>; 3]> {
    let total = added.len() + removed.len() + changed.len();
    if total == 0 {
        None
    } else if total > MAX_SIGNAL_IDS {
        Some([Vec::new(), Vec::new(), Vec::new()])
    } else {
        Some([added.to_vec(), removed.to_vec(), changed.to_vec()])
    }
}

pub struct GameDataIface {
    /// Shared with the mover's thread (`shared`): every call reads under one read lock, so a page
    /// never sees half of the mover's index swap.
    collection: Arc<Shared>,
    /// The manager's settings (GetSettings, SetSetting), shared with the identification thread.
    settings: Arc<SettingsStore>,
    /// The box art: the records' `art`, OpenArt, DeleteArtwork, and Delete's, FixMatch's and
    /// SetSystem's removals.
    art: Arc<ArtStore>,
    /// The identification tables in the state folder (Candidates, FixMatch's match), shared with
    /// the identification thread.
    tables: Arc<Tables>,
    /// The covers the helper refused for good (`covers.rs`), which DeleteArtwork clears; shared
    /// with the identification thread.
    missed: Arc<Missed>,
    free_bytes: FreeBytes,
    /// What Delete, FixMatch and SetSystem write.
    folders: Folders,
    /// OpenEntry's (Linux only, above).
    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    opener: ViewOpener,
    /// The import jobs (Import, ListJobs, CancelJob), shared with each job's thread.
    jobs: Arc<Jobs>,
    /// Whether a removable volume is importable now (ImportAvailable), as the follow of Devices1
    /// last read it; false until then.
    importable: Arc<AtomicBool>,
    places: ImportPlaces,
    /// The held scan (Scan, ScanResult, CancelScan, Import's `scan`), shared with the scan's thread
    /// and the follow of Devices1 (an unplug drops it).
    scans: Arc<Scans>,
}

impl GameDataIface {
    pub fn new(
        collection: Collection,
        opener: ViewOpener,
        settings: SettingsStore,
        free_bytes: FreeBytes,
        folders: Folders,
    ) -> Self {
        let jobs = Jobs::load(
            ruya_jobs::table::TableFile::new(folders.state.join(JOBS_FILE), JOBS_FORMAT),
            now_secs(),
        );
        // The art's tokens are read with the index: once here, then after each change of the art.
        let art = ArtStore::new(&folders.art, &folders.art_view);
        art.load();
        GameDataIface {
            collection: Arc::new(Shared::new(collection)),
            settings: Arc::new(settings),
            art: Arc::new(art),
            tables: Arc::new(Tables::in_state(&folders.state)),
            missed: Arc::new(Missed::load(&folders.state)),
            free_bytes,
            folders,
            opener,
            jobs: Arc::new(jobs),
            importable: Arc::new(AtomicBool::new(false)),
            places: ImportPlaces::default(),
            scans: Arc::new(Scans::default()),
        }
    }

    /// Where the imports find the media folder, the staging folder and the helper's socket.
    pub fn with_places(mut self, places: ImportPlaces) -> Self {
        self.places = places;
        self
    }

    /// The import jobs, for the announcer (`Jobs::on_change`).
    pub fn jobs(&self) -> Arc<Jobs> {
        Arc::clone(&self.jobs)
    }

    /// Where the imports find their folders (the media folder, for the follow of Devices1).
    pub fn places(&self) -> &ImportPlaces {
        &self.places
    }

    /// Whether a volume is importable now, which the follow of Devices1 sets on its own thread.
    pub fn importable(&self) -> Arc<AtomicBool> {
        Arc::clone(&self.importable)
    }

    /// The held scan, for the follow of Devices1 (`Scans::volumes`).
    pub fn scans(&self) -> Arc<Scans> {
        Arc::clone(&self.scans)
    }

    /// Import's checks before Devices1 is asked: an empty owner is `NotAllowed` (as CancelJob's
    /// empty profile); an owner that is not a profile id, a volume id that is empty, longer than
    /// `MAX_VOLUME_ID` or not plain text, and `args` off their rules (`import_args_of`,
    /// `ImportArgs::new`) or naming a scan of another volume are `InvalidArgument`; a `scan` that is
    /// not held or did not end ok is `NotFound` (`Scans::claim`, nothing dropped yet); an index that
    /// could not be read is `Failed`; a job that runs is `Busy`.
    pub fn import_check(
        &self,
        volume: &str,
        owner: &str,
        args: &HashMap<String, OwnedValue>,
    ) -> Result<ImportArgs, Status> {
        if owner.is_empty() {
            return Err(Status::NotAllowed);
        }
        if !ruya_ids::valid_profile_id(owner) || !collection::valid_volume_id(volume) {
            return Err(Status::InvalidArgument);
        }
        let args = import_args_of(args, self.read()?.systems_file())?;
        if let Some(scan) = &args.scan {
            self.scans.claim(scan, volume, false, Instant::now())?;
        }
        self.read()?.index()?;
        if self.jobs.busy()? {
            return Err(Status::Busy);
        }
        Ok(args)
    }

    /// Scan's checks before Devices1 is asked: a volume id as Import's (`InvalidArgument`), an
    /// index that could not be read (`Failed`: no duplicate could be predicted), a job that runs
    /// (`Busy`, A16 point 8).
    pub fn scan_check(&self, volume: &str) -> Result<(), Status> {
        if !collection::valid_volume_id(volume) {
            return Err(Status::InvalidArgument);
        }
        self.read()?.index()?;
        // Only a read: an Import whose job starts while this Scan asks Devices1 still runs beside
        // the scan (accepted, RUY-1745 review: both only read the drive, and the job table's
        // `start` refuses a second job).
        if self.jobs.busy()? {
            return Err(Status::Busy);
        }
        Ok(())
    }

    /// ScanResult: the Scan record, its ScanSystem, ScanIncomplete and ScanProblem records (empty
    /// while it runs); `not-found` with empty records when no scan held has that id.
    pub fn scan_result_reply(&self, id: &str) -> ScanResultReply {
        match self.scans.result(id, Instant::now()) {
            Ok(view) => {
                let (systems, incomplete, problems) = match &view {
                    View::Running => (Vec::new(), Vec::new(), Vec::new()),
                    View::Finished(summary) => (
                        summary.systems.iter().map(scan_system_record).collect(),
                        summary
                            .incomplete
                            .iter()
                            .map(scan_incomplete_record)
                            .collect(),
                        summary.problems.iter().map(scan_problem_record).collect(),
                    ),
                };
                (
                    Status::Ok.as_str().to_owned(),
                    scan_record(&view),
                    systems,
                    incomplete,
                    problems,
                )
            }
            Err(status) => (
                status.as_str().to_owned(),
                Dict::new(),
                Vec::new(),
                Vec::new(),
                Vec::new(),
            ),
        }
    }

    pub fn cancel_scan_reply(&self, id: &str) -> String {
        self.scans.cancel(id, Instant::now()).as_str().to_owned()
    }

    pub fn list_jobs_reply(&self) -> (String, Vec<(String, JobDict)>) {
        reply(self.jobs.list())
    }

    /// JobProblems: the ScanProblem records of the job; none for an id no job has.
    pub fn job_problems_reply(&self, job: &str) -> (String, Vec<Dict>) {
        reply(
            self.jobs
                .problems(job)
                .map(|named| named.iter().map(scan_problem_record).collect()),
        )
    }

    pub fn cancel_job_reply(&self, job: &str, profile: &str, admin: bool) -> String {
        self.jobs.cancel(job, profile, admin).as_str().to_owned()
    }

    pub fn import_available_reply(&self) -> (String, bool) {
        (
            Status::Ok.as_str().to_owned(),
            self.importable.load(Ordering::SeqCst),
        )
    }

    /// `JobChanged(owner, job)` for one change (`jobs::announcer` paces them).
    pub async fn announce_job(emitter: &SignalEmitter<'_>, change: &Change) {
        if let Err(e) = Self::job_changed(emitter, &change.owner, &change.record).await {
            eprintln!("ruya-gamedata: JobChanged not sent: {e}");
        }
    }

    /// `ImportAvailableChanged(available)`.
    pub async fn announce_import_available(emitter: &SignalEmitter<'_>, available: bool) {
        if let Err(e) = Self::import_available_changed(emitter, available).await {
            eprintln!("ruya-gamedata: ImportAvailableChanged not sent: {e}");
        }
    }

    /// The collection, for the mover (`mover::import` on its own thread).
    pub fn shared(&self) -> Arc<Shared> {
        Arc::clone(&self.collection)
    }

    /// The settings, for the identification thread (artwork on or off).
    pub fn settings(&self) -> Arc<SettingsStore> {
        Arc::clone(&self.settings)
    }

    /// The identification tables, for the identification thread.
    pub fn tables(&self) -> Arc<Tables> {
        Arc::clone(&self.tables)
    }

    /// The box art store.
    pub fn art(&self) -> Arc<ArtStore> {
        Arc::clone(&self.art)
    }

    /// The missed covers, for the identification thread's cover fetch.
    pub fn missed(&self) -> Arc<Missed> {
        Arc::clone(&self.missed)
    }

    fn read(&self) -> Result<RwLockReadGuard<'_, Collection>, Status> {
        self.collection.read()
    }

    /// `EntriesChanged` for what a job, a Delete, a FixMatch or a SetSystem changed (each set's id once), as
    /// `signal_ids` caps it; nothing is sent when nothing changed.
    pub async fn announce(
        emitter: &SignalEmitter<'_>,
        added: &[String],
        removed: &[String],
        changed: &[String],
    ) {
        let Some([added, removed, changed]) = signal_ids(added, removed, changed) else {
            return;
        };
        if let Err(e) = Self::entries_changed(emitter, &added, &removed, &changed).await {
            eprintln!("ruya-gamedata: EntriesChanged not sent: {e}");
        }
    }

    /// Delete: the status and the ids removed (`manage::delete` on the opened folders). Blocking
    /// (the bus method runs it off the executor).
    pub fn delete_reply(&self, ids: &[String]) -> (String, Vec<String>) {
        delete_in(&self.collection, &self.art, &self.folders, ids)
    }

    /// DeleteArtwork: the status and the entries whose art it removed (for EntriesChanged's
    /// `changed`). Blocking, as `delete_reply`.
    pub fn delete_artwork_reply(&self) -> (String, Vec<String>) {
        delete_artwork_in(&self.collection, &self.art, &self.missed)
    }

    /// FixMatch: the status and the id whose record changed (none when nothing changed or the
    /// fix was refused). Blocking, as `delete_reply`.
    pub fn fix_match_reply(
        &self,
        id: &str,
        fix: &HashMap<String, OwnedValue>,
    ) -> (String, Vec<String>) {
        fix_in(
            &self.collection,
            &self.tables,
            &self.art,
            &self.folders,
            id,
            fix,
        )
    }

    /// SetSystem: the status, its KeptEntry records and the ids filed (for EntriesChanged's
    /// `changed`). Blocking, as `delete_reply`.
    pub fn set_system_reply(
        &self,
        ids: &[String],
        system: &str,
    ) -> (String, Vec<Dict>, Vec<String>) {
        set_system_in(&self.collection, &self.art, &self.folders, ids, system)
    }

    fn systems_reply(&self) -> (String, Vec<(String, String, String)>) {
        let systems = match self.read() {
            Ok(c) => c
                .systems()
                .iter()
                .map(|s| (s.id.clone(), s.name.clone(), s.libretro.clone()))
                .collect(),
            Err(status) => return (status.as_str().to_owned(), Vec::new()),
        };
        (Status::Ok.as_str().to_owned(), systems)
    }

    pub fn count_reply(&self, filter: &HashMap<String, OwnedValue>) -> (String, u32, u64) {
        match filter_of(filter).and_then(|f| self.read()?.count(&f)) {
            Ok((entries, bytes)) => (Status::Ok.as_str().to_owned(), entries, bytes),
            Err(status) => (status.as_str().to_owned(), 0, 0),
        }
    }

    pub fn entries_on_reply(&self, volume: &str, ids: &[String]) -> (String, Vec<String>) {
        match self.read().and_then(|c| c.entries_on(volume, ids)) {
            Ok(on) => (Status::Ok.as_str().to_owned(), on),
            Err(status) => (status.as_str().to_owned(), Vec::new()),
        }
    }

    /// ListEntries: one page of Entry records.
    pub fn entries_reply(
        &self,
        filter: &HashMap<String, OwnedValue>,
        offset: u32,
        limit: u32,
    ) -> (String, Vec<Dict>) {
        let page = filter_of(filter).and_then(|f| {
            let c = self.read()?;
            let page = c.entries(&f, offset, limit)?;
            let art = self.art.tokens()?;
            Ok(page.into_iter().map(|e| entry_record(e, &art)).collect())
        });
        match page {
            Ok(records) => (Status::Ok.as_str().to_owned(), records),
            Err(status) => (status.as_str().to_owned(), Vec::new()),
        }
    }

    /// ManageList: one page of ManageEntry records.
    pub fn manage_list_reply(
        &self,
        filter: &HashMap<String, OwnedValue>,
        offset: u32,
        limit: u32,
    ) -> (String, Vec<Dict>) {
        reply(manage_filter_of(filter).and_then(|f| {
            let c = self.read()?;
            let page = c.manage_entries(&f, offset, limit)?;
            let art = self.art.tokens()?;
            Ok(page.into_iter().map(|e| manage_record(e, &art)).collect())
        }))
    }

    pub fn manage_systems_reply(&self) -> (String, Vec<SystemCount>) {
        reply(self.read().and_then(|c| c.manage_systems()))
    }

    /// Candidates: the entry is looked up under the read lock, its system's table read after it
    /// (memory, else one file), then searched (`ident::candidates`).
    pub fn candidates_reply(&self, id: &str, query: &str) -> (String, Vec<Dict>) {
        reply(
            self.read()
                .and_then(|c| c.candidates_for(id, query))
                .map(|entry| {
                    let table = self.tables.get(&entry.system);
                    ident::candidates(&entry, table.as_deref(), query)
                        .iter()
                        .map(candidate_record)
                        .collect()
                }),
        )
    }

    pub fn settings_reply(&self) -> (String, Dict) {
        reply(self.settings.get().map(settings_record))
    }

    /// SetSetting; artwork turned on wakes the identification of every system with an
    /// unidentified entry and the cover fetch of every identified entry without art (ADR-048 A14
    /// point 4: nothing was fetched while it was off); turned off, it ends the tries by itself.
    pub fn set_setting_reply(&self, key: &str, value: &Value<'_>) -> String {
        let set = Setting::parse(key, value).and_then(|s| self.settings.set(s).map(|()| s));
        if set == Ok(Setting::Artwork(true)) {
            self.collection.wake_unidentified();
            self.collection.wake_art_all();
        }
        if set == Ok(Setting::Artwork(false)) {
            self.collection.wake_art_off();
        }
        reply(set.map(|_| ())).0
    }

    /// ListLocations: the free space is read (one statvfs) before the index's read lock.
    pub fn locations_reply(&self) -> (String, Vec<Dict>) {
        let free = (self.free_bytes)();
        reply(self.read().and_then(|c| {
            let locations = c.locations(free)?;
            Ok(locations.iter().map(location_record).collect())
        }))
    }
}

fn delete_in(
    shared: &Shared,
    art: &ArtStore,
    folders: &Folders,
    ids: &[String],
) -> (String, Vec<String>) {
    reply(folders.change("Delete", |fs, store| {
        manage::delete(shared, fs, store, art, ids)
    }))
}

/// DeleteArtwork (`ArtStore::delete_all`): the entries of the index whose art was removed (an
/// orphan's art, kept by a start whose index did not read cleanly, is no entry to announce; none
/// when the index cannot be read), and "failed" when the folder did not read or a file stayed.
/// The missed covers are forgotten first, and the cover fetch is woken after (ADR-048 A14,
/// RUY-1450 decision 7: with artwork on the art downloads again; off, the fetch does nothing).
fn delete_artwork_in(shared: &Shared, art: &ArtStore, missed: &Missed) -> (String, Vec<String>) {
    missed.clear();
    let (mut removed, done) = art.delete_all();
    shared.wake_art_all();
    match shared.read().and_then(|c| {
        let index = c.index()?;
        removed.retain(|id| index.get(id).is_some());
        Ok(())
    }) {
        Ok(()) => {}
        Err(_) => removed.clear(),
    }
    (reply(done).0, removed)
}

fn fix_in(
    shared: &Shared,
    tables: &Tables,
    art: &ArtStore,
    folders: &Folders,
    id: &str,
    fix: &HashMap<String, OwnedValue>,
) -> (String, Vec<String>) {
    let changed = fix_of(fix).and_then(|fix| {
        folders.change("FixMatch", |_, store| {
            manage::fix_match(shared, tables, art, store, id, &fix)
        })
    });
    reply(changed.map(|changed| {
        if changed {
            vec![id.to_owned()]
        } else {
            Vec::new()
        }
    }))
}

fn set_system_in(
    shared: &Shared,
    art: &ArtStore,
    folders: &Folders,
    ids: &[String],
    system: &str,
) -> (String, Vec<Dict>, Vec<String>) {
    let (status, done) = reply(folders.change("SetSystem", |fs, store| {
        set_system(shared, art, fs, store, ids, system)
    }));
    let kept = done.kept.iter().map(kept_record).collect();
    (status, kept, done.filed)
}

/// What an import's start needs off the bus's executor.
struct ImportStart {
    shared: Arc<Shared>,
    jobs: Arc<Jobs>,
    folders: Folders,
    places: ImportPlaces,
    scans: Arc<Scans>,
    connection: zbus::Connection,
}

/// The volume `id` of `volumes` as `Import` and `Scan` take it (`volume.rs`: one plain name below
/// the media folder, opened and checked on its handle; else `NotFound`, logged with why), with
/// its opened folder, and the import helper's uid (`Failed` when its user does not exist).
fn open_volume<'a>(
    what: &str,
    places: &ImportPlaces,
    folders: &Folders,
    volumes: &'a [Volume],
    id: &str,
) -> Result<(&'a Volume, ruya_fs::Dir, u32), Status> {
    let Some((found, name)) = volume::find(volumes, id, &places.media) else {
        eprintln!("ruya-gamedata: {what}: volume {id:?} is not a mounted removable volume in the media folder");
        return Err(Status::NotFound);
    };
    let var_dev = volume::device_of(&folders.collection).map_err(|e| {
        eprintln!("ruya-gamedata: {what}: the collection's device is not read: {e}");
        Status::Failed
    })?;
    let drive = volume::open_drive(&places.media, name, var_dev).map_err(|e| {
        eprintln!("ruya-gamedata: {what}: volume {id:?} is refused: {e}");
        Status::NotFound
    })?;
    let helper_uid =
        ruya_users::uid_of(ruya_romimport_wire::wire::HELPER_USER).ok_or_else(|| {
            eprintln!(
                "ruya-gamedata: {what}: no user {}",
                ruya_romimport_wire::wire::HELPER_USER
            );
            Status::Failed
        })?;
    Ok((found, drive, helper_uid))
}

/// Start an import of the volume `id` of `volumes` for `owner` (`open_volume`), then
/// [`launch_import`] over the helper ([`HelperRun`]). Blocking (the bus method runs it off the
/// executor).
fn start_import(
    start: ImportStart,
    volumes: &[Volume],
    id: &str,
    owner: &str,
    args: ImportArgs,
) -> Result<String, Status> {
    let (found, drive, helper_uid) =
        open_volume("Import", &start.places, &start.folders, volumes, id)?;
    let connection = start.connection;
    let (places, folders) = (start.places, start.folders);
    let launched = launch_import(
        &start.jobs,
        &start.scans,
        &start.shared,
        (id, owner, &found.title()),
        args,
        move |job| HelperRun {
            drive,
            stage: places.stage,
            job: job.to_owned(),
            socket: places.socket,
            folders,
            helper_uid,
            added: Box::new(
                move |added| match SignalEmitter::new(&connection, OBJECT_PATH) {
                    Ok(emitter) => futures_lite::future::block_on(GameDataIface::announce(
                        &emitter,
                        added,
                        &[],
                        &[],
                    )),
                    Err(e) => eprintln!("ruya-gamedata: EntriesChanged not sent: {e}"),
                },
            ),
        },
    );
    launched.map(|(job, _)| job)
}

/// An import once its volume is open, `what` being (volume id, owner, the job's title): the held
/// `scan` of `args` is taken first, so one dropped since `import_check` (a new Scan or an unplug
/// while Devices1 was asked) is `NotFound` and no job starts (A16 point 7); then the job starts and
/// runs on its own thread over the `io` made for its id (`import::run`), for exactly
/// `args.wanted`, the groups the helper is asked for and the mover takes. A job refused after the
/// take (two imports at once, both past `import_check`'s read of the table: accepted, as both
/// checks only read) leaves the scan taken: the shell scans again. The thread's handle (tests
/// wait on it).
fn launch_import<I: ImportIo + Send + 'static>(
    jobs: &Arc<Jobs>,
    scans: &Scans,
    shared: &Arc<Shared>,
    (volume, owner, title): (&str, &str, &str),
    args: ImportArgs,
    io: impl FnOnce(&str) -> I,
) -> Result<(String, std::thread::JoinHandle<()>), Status> {
    if let Some(scan) = &args.scan {
        if let Err(status) = scans.claim(scan, volume, true, Instant::now()) {
            eprintln!(
                "ruya-gamedata: Import: scan {scan} is no longer held ({})",
                status.as_str()
            );
            return Err(Status::NotFound);
        }
    }
    let (job, control) = jobs.start(owner, title, now_secs())?;
    let mut run = io(&job);
    let (jobs_run, shared, id) = (Arc::clone(jobs), Arc::clone(shared), job.clone());
    let wanted = args.wanted;
    let spawned = std::thread::Builder::new()
        .name("import".into())
        .spawn(move || {
            import::run(
                &mut run,
                &shared,
                &jobs_run,
                (&id, &control),
                &wanted,
                &now_secs,
            )
        });
    match spawned {
        Ok(handle) => Ok((job, handle)),
        Err(e) => {
            eprintln!("ruya-gamedata: Import: the job's thread does not start: {e}");
            jobs.finish(
                &job,
                ruya_jobs::record::STATUS_FAILED,
                REASON_HELPER,
                now_secs(),
            );
            Err(Status::Failed)
        }
    }
}

/// What a scan's start needs off the bus's executor.
struct ScanStart {
    shared: Arc<Shared>,
    folders: Folders,
    places: ImportPlaces,
    scans: Arc<Scans>,
    connection: zbus::Connection,
}

/// Start a scan of the volume `id` of `volumes` (`open_volume`, as Import), held from now on
/// (it replaces the held one), then its thread (`scan::run`), which sends `ScanFinished` once.
/// Blocking (the bus method runs it off the executor).
fn start_scan(start: ScanStart, volumes: &[Volume], id: &str) -> Result<String, Status> {
    let (_, drive, _) = open_volume("Scan", &start.places, &start.folders, volumes, id)?;
    let (scan_id, control) = start.scans.start(id, Instant::now())?;
    let mut io = HelperScan {
        drive,
        socket: start.places.socket,
    };
    let connection = start.connection;
    let (scans, shared, thread_id) = (Arc::clone(&start.scans), start.shared, scan_id.clone());
    let spawned = std::thread::Builder::new()
        .name("scan".into())
        .spawn(move || {
            let finished = |scan: &str| match SignalEmitter::new(&connection, OBJECT_PATH) {
                Ok(emitter) => {
                    if let Err(e) =
                        futures_lite::future::block_on(GameDataIface::scan_finished(&emitter, scan))
                    {
                        eprintln!("ruya-gamedata: ScanFinished not sent: {e}");
                    }
                }
                Err(e) => eprintln!("ruya-gamedata: ScanFinished not sent: {e}"),
            };
            scan::run(
                &mut io,
                &scans,
                &shared,
                &thread_id,
                &control,
                &finished,
                &Instant::now,
            )
        });
    if let Err(e) = spawned {
        eprintln!("ruya-gamedata: Scan: the scan's thread does not start: {e}");
        start.scans.forget(&scan_id);
        return Err(Status::Failed);
    }
    Ok(scan_id)
}

/// `Import`'s `args` from its `a{sv}`: `scan` (s) and `systems` (as), their rules
/// `ImportArgs::new`'s against `systems`; another key (`location` included, RUY-1420) or another
/// type is `InvalidArgument`.
pub fn import_args_of(
    dict: &HashMap<String, OwnedValue>,
    systems: &ruya_systems::Systems,
) -> Result<ImportArgs, Status> {
    let (mut scan, mut chosen) = (None, None);
    for (key, value) in dict {
        match key.as_str() {
            "scan" => scan = Some(string(value)?),
            "systems" => chosen = Some(strings(value)?),
            _ => return Err(Status::InvalidArgument),
        }
    }
    ImportArgs::new(scan, chosen, systems)
}

/// FixMatch's `fix` from its `a{sv}`: exactly one key, its value an `s` (`Fix::new` checks the
/// rest); anything else is `InvalidArgument`.
pub fn fix_of(dict: &HashMap<String, OwnedValue>) -> Result<Fix, Status> {
    let mut pairs = dict.iter();
    match (pairs.next(), pairs.next()) {
        (Some((key, value)), None) => Fix::new(key, &string(value)?),
        _ => Err(Status::InvalidArgument),
    }
}

/// A call's answer: "ok" and the value, else the status and the value's empty default.
fn reply<T: Default>(result: Result<T, Status>) -> (String, T) {
    match result {
        Ok(value) => (Status::Ok.as_str().to_owned(), value),
        Err(status) => (status.as_str().to_owned(), T::default()),
    }
}

/// A record from its keys and values (an fd, the one value that cannot be owned this way, is
/// never one here).
fn dict<'a>(entries: impl IntoIterator<Item = (&'a str, Value<'static>)>) -> Dict {
    entries
        .into_iter()
        .filter_map(|(k, v)| OwnedValue::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

/// The `Entry` record `ListEntries` serves, with the tokens `art` holds for it (public for the
/// contract test).
pub fn entry_record(e: &Entry, art: &Tokens) -> Dict {
    let mut record = shared_record(e, art);
    // The picture behind it (ADR-048 A35 point 13): the console's own, so the manager's record,
    // which an app reads, has neither.
    let token = |role| Value::from(art.of(&e.id, role).to_owned());
    record.extend(dict([
        ("art_snap", token(ArtRole::Snap)),
        ("art_title", token(ArtRole::Title)),
    ]));
    record
}

/// What the `Entry` and the `ManageEntry` record have in common.
fn shared_record(e: &Entry, art: &Tokens) -> Dict {
    let hashes = |sha1: &str| HashMap::from([("sha1".to_owned(), sha1.to_owned())]);
    let members: Vec<(String, u64, HashMap<String, String>)> = e
        .members
        .iter()
        .map(|m| (m.name.clone(), m.size, hashes(&m.sha1)))
        .collect();
    let mut entries = vec![
        ("id", Value::from(e.id.clone())),
        ("title", Value::from(e.title.clone())),
        ("system", Value::from(e.system.clone())),
        ("hashes", Value::from(hashes(&e.primary().sha1))),
        // The bytes before the dump in the primary member, as the mover hashed it (ADR-048 A23).
        ("header", Value::from(e.header())),
        ("members", Value::from(members)),
        // The index's count, the import's (RUY-1591); never more than 128 (`check_disc_count`).
        (
            "discs",
            Value::from(u32::try_from(e.discs()).unwrap_or(u32::MAX)),
        ),
        ("available", Value::from(e.available())),
        // Whether the entry matched a row of its system's table (RUY-1767): when not, its title is
        // the file's stem and `region` is absent.
        ("identified", Value::from(e.identified())),
        // The version token of its box art (RUY-1796); "" when it has none.
        ("art", Value::from(art.of(&e.id, ArtRole::Cover).to_owned())),
    ];
    if let Some(region) = &e.region {
        entries.push(("region", Value::from(region.clone())));
    }
    dict(entries)
}

/// The `ManageEntry` record `ManageList` serves: the Entry record and the manager's keys (public
/// for the contract test). `match` is the matched row's sha1 ("" when unidentified); `missing` is
/// empty until in-place locations exist.
pub fn manage_record(e: &Entry, art: &Tokens) -> Dict {
    let mut record = shared_record(e, art);
    record.extend(dict([
        ("location", Value::from(e.location())),
        ("match", Value::from(e.match_id().to_owned())),
        ("added", Value::from(e.added)),
        ("missing", Value::from(Vec::<String>::new())),
    ]));
    record
}

/// The `Candidate` record `Candidates` serves (public for the contract test).
pub fn candidate_record(c: &Candidate) -> Dict {
    let mut entries = vec![
        ("match", Value::from(c.match_id.clone())),
        ("title", Value::from(c.title.clone())),
        ("system", Value::from(c.system.clone())),
    ];
    if let Some(region) = &c.region {
        entries.push(("region", Value::from(region.clone())));
    }
    dict(entries)
}

/// The `KeptEntry` record `SetSystem` serves (public for the contract test).
pub fn kept_record(k: &Kept) -> Dict {
    let mut entries = vec![
        ("id", Value::from(k.id.clone())),
        ("reason", Value::from(k.reason.as_str())),
    ];
    if let Reason::Duplicate { twin, twin_title } = &k.reason {
        entries.push(("twin", Value::from(twin.clone())));
        entries.push(("twin_title", Value::from(twin_title.clone())));
    }
    dict(entries)
}

/// The `Location` record `ListLocations` serves (public for the contract test).
pub fn location_record(l: &Location) -> Dict {
    dict([
        ("id", Value::from(l.id.clone())),
        ("name", Value::from(l.name.clone())),
        ("kind", Value::from(l.kind.as_str())),
        ("present", Value::from(l.present)),
        ("entries", Value::from(l.entries)),
        ("needs_system", Value::from(l.needs_system)),
        ("bytes", Value::from(l.bytes)),
        ("free", Value::from(l.free)),
    ])
}

/// The Scan record `ScanResult` serves (public for the contract test): while the scan runs its
/// state, an empty status and reason and every count 0.
pub fn scan_record(view: &View) -> Dict {
    let ended;
    let (state, status, reason, c) = match view {
        View::Running => {
            ended = scan::Counts::default();
            (scan::STATE_RUNNING, "", "", &ended)
        }
        View::Finished(s) => (scan::STATE_FINISHED, s.status, s.reason, &s.counts),
    };
    dict([
        ("state", Value::from(state)),
        ("status", Value::from(status)),
        ("reason", Value::from(reason)),
        ("files", Value::from(c.files)),
        ("folders", Value::from(c.folders)),
        ("games", Value::from(c.games)),
        ("bytes", Value::from(c.bytes)),
        ("duplicates", Value::from(c.duplicates)),
        ("not_games", Value::from(c.not_games)),
        ("incomplete", Value::from(c.incomplete)),
        ("problems", Value::from(c.problems)),
    ])
}

/// The ScanSystem record (public for the contract test).
pub fn scan_system_record(row: &SystemRow) -> Dict {
    dict([
        ("system", Value::from(row.system.clone())),
        ("games", Value::from(row.games)),
        ("multi_disc", Value::from(row.multi_disc)),
        ("bytes", Value::from(row.bytes)),
        ("unchecked", Value::from(row.unchecked)),
    ])
}

/// The ScanIncomplete record (public for the contract test): names only, never a path.
pub fn scan_incomplete_record(i: &ruya_romimport_wire::wire::ScanIncomplete) -> Dict {
    dict([
        ("title", Value::from(i.title.clone())),
        ("missing", Value::from(i.missing.clone())),
    ])
}

/// The ScanProblem record, a scan's and a job's (public for the contract test): a drive-relative name, never a host
/// path or a mount point (A16 point 12); `reason` the stable word, `code` the problem's exact name.
pub fn scan_problem_record(p: &NamedProblem) -> Dict {
    dict([
        ("file", Value::from(p.file.clone())),
        ("member", Value::from(p.member.clone())),
        ("reason", Value::from(p.code.reason())),
        ("code", Value::from(p.code.name())),
    ])
}

/// The `Settings` record `GetSettings` serves (public for the contract test).
pub fn settings_record(s: Settings) -> Dict {
    dict([("artwork", Value::from(s.artwork))])
}

/// The filter of `ListEntries` from its `a{sv}`: the keys `system` (s), `sha1s` and `ids` (as);
/// another key or another type is `InvalidArgument`, and so is a value `Filter::new` refuses.
pub fn filter_of(dict: &HashMap<String, OwnedValue>) -> Result<Filter, Status> {
    let (mut system, mut sha1s, mut ids) = (None, None, None);
    for (key, value) in dict {
        match key.as_str() {
            "system" => system = Some(string(value)?),
            "sha1s" => sha1s = Some(strings(value)?),
            "ids" => ids = Some(strings(value)?),
            _ => return Err(Status::InvalidArgument),
        }
    }
    Filter::new(system, sha1s, ids)
}

/// The filter of `ManageList` from its `a{sv}`: the keys `system`, `location` and `state` (s) and
/// `ids` (as); another key, another type, a state that is not one of its words, or a value
/// `ManageFilter::new` refuses is `InvalidArgument`.
pub fn manage_filter_of(dict: &HashMap<String, OwnedValue>) -> Result<ManageFilter, Status> {
    let (mut system, mut ids, mut location, mut state) = (None, None, None, None);
    for (key, value) in dict {
        match key.as_str() {
            "system" => system = Some(string(value)?),
            "ids" => ids = Some(strings(value)?),
            "location" => location = Some(string(value)?),
            "state" => {
                let word = string(value)?;
                state = Some(EntryState::parse(&word).ok_or(Status::InvalidArgument)?);
            }
            _ => return Err(Status::InvalidArgument),
        }
    }
    ManageFilter::new(system, ids, location, state)
}

/// An `s` value.
fn string(value: &Value) -> Result<String, Status> {
    <&str>::try_from(value)
        .map(str::to_owned)
        .map_err(|_| Status::InvalidArgument)
}

/// An `as` value.
fn strings(value: &Value) -> Result<Vec<String>, Status> {
    if value.value_signature() != "as" {
        return Err(Status::InvalidArgument);
    }
    let owned = value.try_clone().map_err(|_| Status::InvalidArgument)?;
    Vec::<String>::try_from(owned).map_err(|_| Status::InvalidArgument)
}

/// The interface. zvariant has no fd type off Unix, so the host build (development on the session
/// bus, the Windows tests) serves every method but OpenEntry and OpenArt; the contract test lists
/// them as not built there. One macro holds the shared methods, so both builds serve the same
/// code (a `#[cfg]` on one method of an `#[interface]` would still introspect it, as `()`).
macro_rules! gamedata_interface {
    ($($linux_only:tt)*) => {
        #[interface(name = "org.ruyaos.GameData1")]
        impl GameDataIface {
            fn list_systems(&self) -> (String, Vec<(String, String, String)>) {
                self.systems_reply()
            }

            fn list_entries(
                &self,
                filter: HashMap<String, OwnedValue>,
                offset: u32,
                limit: u32,
            ) -> (String, Vec<Dict>) {
                self.entries_reply(&filter, offset, limit)
            }

            fn count_entries(&self, filter: HashMap<String, OwnedValue>) -> (String, u32, u64) {
                self.count_reply(&filter)
            }

            fn entries_on(&self, volume: String, ids: Vec<String>) -> (String, Vec<String>) {
                self.entries_on_reply(&volume, &ids)
            }

            fn manage_list(
                &self,
                filter: HashMap<String, OwnedValue>,
                offset: u32,
                limit: u32,
            ) -> (String, Vec<Dict>) {
                self.manage_list_reply(&filter, offset, limit)
            }

            fn manage_systems(&self) -> (String, Vec<SystemCount>) {
                self.manage_systems_reply()
            }

            fn candidates(&self, id: String, query: String) -> (String, Vec<Dict>) {
                self.candidates_reply(&id, &query)
            }

            fn get_settings(&self) -> (String, Dict) {
                self.settings_reply()
            }

            /// Writes the settings file (one small atomic write) on the bus's thread.
            fn set_setting(&self, key: String, value: OwnedValue) -> String {
                self.set_setting_reply(&key, &value)
            }

            fn list_locations(&self) -> (String, Vec<Dict>) {
                self.locations_reply()
            }

            /// Writes the collection off the executor (`blocking::unblock`), then announces what it
            /// changed.
            async fn fix_match(
                &self,
                #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
                id: String,
                fix: HashMap<String, OwnedValue>,
            ) -> String {
                let (shared, tables, art, folders) =
                    (self.shared(), self.tables(), self.art(), self.folders.clone());
                let (status, changed) =
                    blocking::unblock(move || fix_in(&shared, &tables, &art, &folders, &id, &fix))
                        .await;
                Self::announce(&emitter, &[], &[], &changed).await;
                status
            }

            /// As `fix_match`: the filed ids are announced once, then the kept ones answered.
            async fn set_system(
                &self,
                #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
                ids: Vec<String>,
                system: String,
            ) -> (String, Vec<Dict>) {
                let (shared, art, folders) = (self.shared(), self.art(), self.folders.clone());
                let (status, kept, filed) = blocking::unblock(move || {
                    set_system_in(&shared, &art, &folders, &ids, &system)
                })
                .await;
                Self::announce(&emitter, &[], &[], &filed).await;
                (status, kept)
            }

            /// As `fix_match`: the removed ids are announced, then answered.
            async fn delete(
                &self,
                #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
                ids: Vec<String>,
            ) -> (String, Vec<String>) {
                let (shared, art, folders) = (self.shared(), self.art(), self.folders.clone());
                let reply =
                    blocking::unblock(move || delete_in(&shared, &art, &folders, &ids)).await;
                Self::announce(&emitter, &[], &reply.1, &[]).await;
                reply
            }

            /// Removes every art file off the executor, then announces the entries whose art
            /// went as `changed`.
            async fn delete_artwork(
                &self,
                #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
            ) -> String {
                let (shared, art, missed) = (self.shared(), self.art(), self.missed());
                let (status, changed) =
                    blocking::unblock(move || delete_artwork_in(&shared, &art, &missed)).await;
                Self::announce(&emitter, &[], &[], &changed).await;
                status
            }

            /// Starts a scan (`start_scan`, off the executor) after `scan_check` and one
            /// `ListVolumes` of Devices1; its id, or "" with the status.
            async fn scan(
                &self,
                #[zbus(connection)] connection: &zbus::Connection,
                volume: String,
            ) -> (String, String) {
                if let Err(status) = self.scan_check(&volume) {
                    return (status.as_str().to_owned(), String::new());
                }
                let volumes = match crate::devices::list_volumes(connection).await {
                    Ok(volumes) => volumes,
                    Err(e) => {
                        eprintln!("ruya-gamedata: Scan: Devices1's volumes are not read: {e}");
                        return (Status::NotFound.as_str().to_owned(), String::new());
                    }
                };
                let start = ScanStart {
                    shared: self.shared(),
                    folders: self.folders.clone(),
                    places: self.places.clone(),
                    scans: self.scans(),
                    connection: connection.clone(),
                };
                reply(blocking::unblock(move || start_scan(start, &volumes, &volume)).await)
            }

            // The tuple spelled out: the interface macro serves a written tuple as its out args.
            fn scan_result(&self, scan: String) -> (String, Dict, Vec<Dict>, Vec<Dict>, Vec<Dict>) {
                self.scan_result_reply(&scan)
            }

            fn cancel_scan(&self, scan: String) -> String {
                self.cancel_scan_reply(&scan)
            }

            /// A scan stopped running, whatever the reason (sent once per scan by its thread).
            #[zbus(signal)]
            async fn scan_finished(emitter: &SignalEmitter<'_>, scan: &str) -> zbus::Result<()>;

            /// Starts an import job (`start_import`, off the executor) after `import_check` and
            /// one `ListVolumes` of Devices1; its id, or "" with the status.
            async fn import(
                &self,
                #[zbus(connection)] connection: &zbus::Connection,
                volume: String,
                owner: String,
                args: HashMap<String, OwnedValue>,
            ) -> (String, String) {
                let args = match self.import_check(&volume, &owner, &args) {
                    Ok(args) => args,
                    Err(status) => return (status.as_str().to_owned(), String::new()),
                };
                let volumes = match crate::devices::list_volumes(connection).await {
                    Ok(volumes) => volumes,
                    Err(e) => {
                        eprintln!("ruya-gamedata: Import: Devices1's volumes are not read: {e}");
                        return (Status::NotFound.as_str().to_owned(), String::new());
                    }
                };
                let start = ImportStart {
                    shared: self.shared(),
                    jobs: self.jobs(),
                    folders: self.folders.clone(),
                    places: self.places.clone(),
                    scans: self.scans(),
                    connection: connection.clone(),
                };
                reply(
                    blocking::unblock(move || start_import(start, &volumes, &volume, &owner, args))
                        .await,
                )
            }

            fn list_jobs(&self) -> (String, Vec<(String, JobDict)>) {
                self.list_jobs_reply()
            }

            fn job_problems(&self, job: String) -> (String, Vec<Dict>) {
                self.job_problems_reply(&job)
            }

            fn cancel_job(&self, job: String, profile: String, admin: bool) -> String {
                self.cancel_job_reply(&job, &profile, admin)
            }

            fn import_available(&self) -> (String, bool) {
                self.import_available_reply()
            }

            /// A job changed: its owner and its record (`announce_job`), at most twice a second
            /// per job, its final state always.
            #[zbus(signal)]
            async fn job_changed(
                emitter: &SignalEmitter<'_>,
                owner: &str,
                job: &JobDict,
            ) -> zbus::Result<()>;

            /// Whether a removable volume is importable changed (`announce_import_available`).
            #[zbus(signal)]
            async fn import_available_changed(
                emitter: &SignalEmitter<'_>,
                available: bool,
            ) -> zbus::Result<()>;

            /// The collection changed (`announce`): an import added sets, a Delete removed some, a
            /// FixMatch changed one, a SetSystem filed some; at most `MAX_SIGNAL_IDS` ids, else all three empty.
            #[zbus(signal)]
            async fn entries_changed(
                emitter: &SignalEmitter<'_>,
                added: &[String],
                removed: &[String],
                changed: &[String],
            ) -> zbus::Result<()>;

            $($linux_only)*
        }
    };
}

#[cfg(target_os = "linux")]
gamedata_interface! {
    /// The fds are dropped (closed) once the reply is sent: the service keeps none.
    fn open_entry(&self, id: String) -> (String, Vec<(String, zbus::zvariant::OwnedFd)>) {
        match self.read().and_then(|c| c.open(&self.opener, &id)) {
            Ok(members) => (
                Status::Ok.as_str().to_owned(),
                members
                    .into_iter()
                    .map(|(name, fd)| (name, fd.into()))
                    .collect(),
            ),
            Err(status) => (status.as_str().to_owned(), Vec::new()),
        }
    }

    /// The lookup under the read locks, the opens after them (no I/O under a lock); the answer is
    /// the core's (`art::reply`: the covers that opened on `ok`, none on any other status). The fds
    /// are dropped (closed) once the reply is sent.
    fn open_art(
        &self,
        ids: Vec<String>,
    ) -> (String, Vec<(String, String, zbus::zvariant::OwnedFd)>) {
        let covers = self
            .read()
            .and_then(|c| crate::art::covers(&c, &*self.art.tokens()?, ids));
        let (status, opened) = crate::art::reply(self.art.view(), covers);
        (
            status.as_str().to_owned(),
            opened
                .into_iter()
                .map(|(id, token, fd)| (id, token, fd.into()))
                .collect(),
        )
    }
}

#[cfg(not(target_os = "linux"))]
gamedata_interface! {}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(n: usize, tag: &str) -> Vec<String> {
        (0..n).map(|i| format!("{tag}{i}")).collect()
    }

    /// Criterion 2 (ADR-048 A12.2 point 5): at most 500 ids across the three arrays; 501 sends
    /// three empty arrays ("list again"); nothing changed sends nothing; otherwise never empty.
    #[test]
    fn entries_changed_carries_at_most_500_ids() {
        assert_eq!(signal_ids(&[], &[], &[]), None);
        let empty = Some([Vec::new(), Vec::new(), Vec::new()]);
        assert_eq!(signal_ids(&ids(501, "a"), &[], &[]), empty);
        assert_eq!(
            signal_ids(&ids(200, "a"), &ids(200, "r"), &ids(101, "c")),
            empty
        );
        let at_cap = signal_ids(&ids(300, "a"), &ids(199, "r"), &ids(1, "c")).unwrap();
        assert_eq!(at_cap, [ids(300, "a"), ids(199, "r"), ids(1, "c")]);
        assert_eq!(
            signal_ids(&[], &ids(1, "r"), &[]),
            Some([vec![], ids(1, "r"), vec![]])
        );
        assert_eq!(MAX_SIGNAL_IDS, 500);
    }

    fn dict(pairs: &[(&str, Value<'static>)]) -> HashMap<String, OwnedValue> {
        pairs
            .iter()
            .map(|(k, v)| {
                (
                    (*k).to_owned(),
                    OwnedValue::try_from(v.try_clone().unwrap()).unwrap(),
                )
            })
            .collect()
    }

    /// FixMatch's `fix`: exactly one key, a string; the key's own rules are `Fix::new`'s.
    #[test]
    fn a_fix_is_one_key_and_a_string() {
        assert_eq!(
            fix_of(&dict(&[("title", Value::from(" A "))])),
            Ok(Fix::Title("A".into()))
        );
        for bad in [
            dict(&[]),
            dict(&[("title", Value::from("A")), ("match", Value::from("m"))]),
            dict(&[("title", Value::from(7u32))]),
            // ADR-048 A36: a system is SetSystem's.
            dict(&[("system", Value::from("nes"))]),
            dict(&[("region", Value::from("Europe"))]),
        ] {
            assert_eq!(fix_of(&bad), Err(Status::InvalidArgument), "{bad:?}");
        }
    }

    use ruya_romimport_wire::wire::Wanted;

    /// The helper's side of an import (RUY-1745): the request it was sent, and what it then sends,
    /// staged in `world`'s staging folder; the mover runs over `world`.
    struct ImportByScan {
        world: Arc<std::sync::Mutex<crate::testsupport::World>>,
        asked: Arc<std::sync::Mutex<Option<ruya_romimport_wire::wire::Request>>>,
        messages: Vec<std::io::Result<Vec<u8>>>,
    }

    impl ImportIo for ImportByScan {
        type Conn = crate::import::tests::FakeConn;
        fn free_bytes(&self) -> std::io::Result<u64> {
            Ok(10 << 30)
        }
        fn open(
            &mut self,
            _: &crate::jobs::Control,
            request: &ruya_romimport_wire::wire::Request,
        ) -> std::io::Result<Self::Conn> {
            *self.asked.lock().unwrap() = Some(request.clone());
            Ok(crate::import::tests::FakeConn(
                std::mem::take(&mut self.messages).into(),
            ))
        }
        fn copy_in(
            &mut self,
            _: &Shared,
            entries: &[crate::mover::StagedEntry],
            _: u64,
            wanted: &Wanted,
        ) -> Result<crate::mover::Moved, Status> {
            let mut world = self.world.lock().unwrap();
            world.wanted = wanted.clone();
            world.run(entries)
        }
        fn announce_added(&self, _: &[String]) {}
        fn clean_up(&mut self) {}
    }

    /// An entry as the helper sends it of files staged in `world` (`members`: name and bytes).
    fn helper_entry(
        world: &mut crate::testsupport::World,
        kind: ruya_romimport_wire::wire::EntryKind,
        primary: u16,
        members: &[(&str, &[u8])],
    ) -> std::io::Result<Vec<u8>> {
        use ruya_romimport_wire::wire::{self, Entry, Member, Message};
        let members = members
            .iter()
            .map(|(name, bytes)| {
                let staged = world.stage.put(name, bytes);
                let mut sha1 = [0u8; 20];
                for (n, b) in sha1.iter_mut().enumerate() {
                    *b = u8::from_str_radix(&staged.sha1[2 * n..2 * n + 2], 16).unwrap();
                }
                Member {
                    staged: staged.staged,
                    name: staged.name,
                    size: staged.size,
                    hashes: ruya_romimport_wire::Hashes {
                        sha1,
                        crc32: 0,
                        md5: [0; 16],
                    },
                }
            })
            .collect();
        Ok(wire::encode(&Message::Entry(Entry {
            kind,
            path: "x".into(),
            inner: String::new(),
            primary,
            boot: primary,
            boot_at: 0,
            discs: 1,
            members,
        })))
    }

    /// RUY-1745 (A16 point 6), the path the bus method takes: Import's `args` {scan, systems}
    /// parsed by `import_check`, the job launched (`launch_import`, as `start_import` does), the
    /// helper asked for exactly the chosen groups, and the mover adding only those, even when the
    /// helper sends a group that was not chosen. A scan dropped after `import_check` (a new Scan
    /// while Devices1 is asked) is `NotFound` and starts no job.
    /// An interface over an empty collection of the mover tests' systems, everything in `state`.
    fn iface_in(state: &std::path::Path) -> GameDataIface {
        GameDataIface::new(
            Collection::new(
                crate::testsupport::systems(),
                Ok(crate::index::Index::default()),
            ),
            ViewOpener::new(std::path::Path::new("/nonexistent")),
            crate::settings::SettingsStore::load(crate::settings::SettingsFile::in_state(state)),
            Box::new(|| Ok(5 << 30)),
            Folders {
                collection: state.join("roms"),
                state: state.to_owned(),
                art: state.join("romart"),
                art_view: state.join("romart"),
            },
        )
    }

    /// RUY-1797, triggers 3 and 5: artwork turned on wakes the cover fetch of every entry
    /// (`ArtAll`), turned off ends its tries (`ArtOff`); DeleteArtwork forgets the missed covers and wakes it
    /// after the art is gone (with artwork on it downloads again: `covers.rs`).
    #[test]
    fn artwork_on_and_delete_artwork_wake_the_cover_fetch() {
        use crate::collection::Work;
        use ruya_romfetch_wire::request::ArtKind;
        let state = tempfile::tempdir().unwrap();
        std::fs::create_dir(state.path().join("romart")).unwrap();
        let iface = iface_in(state.path());
        let woken = Arc::new(std::sync::Mutex::new(Vec::new()));
        let told = Arc::clone(&woken);
        iface
            .shared()
            .on_wake(Box::new(move |w| told.lock().unwrap().push(w)));
        let take = || std::mem::take(&mut *woken.lock().unwrap());
        assert_eq!(
            iface.set_setting_reply("artwork", &Value::Bool(false)),
            "ok"
        );
        assert_eq!(take(), [Work::ArtOff]);
        assert_eq!(iface.set_setting_reply("artwork", &Value::Bool(true)), "ok");
        assert_eq!(take(), [Work::ArtAll]);
        let sha = "b".repeat(40);
        iface.missed().insert("nes", &sha, ArtKind::Boxart);
        assert_eq!(iface.delete_artwork_reply().0, "ok");
        assert!(
            !iface.missed().contains("nes", &sha, ArtKind::Boxart),
            "the misses are forgotten"
        );
        assert_eq!(take(), [Work::ArtAll]);
    }

    #[test]
    fn an_import_of_a_scan_asks_for_and_adds_only_the_chosen_systems() {
        use crate::testsupport::World;
        use ruya_romimport_wire::wire::{self, EntryKind, Message, Request};
        use zbus::zvariant::{OwnedValue, Value};
        let state = tempfile::tempdir().unwrap();
        let iface = iface_in(state.path());
        let now = Instant::now();
        let (scan, _) = iface.scans().start("v1", now).unwrap();
        iface
            .scans()
            .finish(&scan, crate::scan::Summary::ended("ok", ""), now);
        let args: HashMap<String, OwnedValue> = [
            ("scan", Value::from(scan.clone())),
            ("systems", Value::from(vec!["nes".to_owned()])),
        ]
        .into_iter()
        .map(|(k, v)| (k.to_owned(), OwnedValue::try_from(v).unwrap()))
        .collect();
        let parsed = iface.import_check("v1", "p1", &args).unwrap();

        let mut world = World::new();
        let shared = Arc::clone(&world.collection);
        let messages = vec![
            helper_entry(&mut world, EntryKind::File, 0, &[("A.nes", b"rom")]),
            helper_entry(
                &mut world,
                EntryKind::Cue,
                1,
                &[("B.cue", b"cue"), ("B.bin", b"track")],
            ),
            Ok(wire::encode(&Message::Done(wire::Done {
                walked: 3,
                entries: 2,
                problems: 0,
                bytes: 11,
                not_games: 0,
            }))),
        ];
        let world = Arc::new(std::sync::Mutex::new(world));
        let asked = Arc::default();
        let io = ImportByScan {
            world: Arc::clone(&world),
            asked: Arc::clone(&asked),
            messages,
        };
        let (job, thread) = launch_import(
            &iface.jobs(),
            &iface.scans(),
            &shared,
            ("v1", "p1", "STICK"),
            parsed,
            |_| io,
        )
        .unwrap();
        thread.join().unwrap();
        assert_eq!(
            *asked.lock().unwrap(),
            Some(Request::Import(Wanted::Only(vec!["nes".into()]))),
            "the helper is asked for the chosen systems only"
        );
        let record = iface.jobs().list().unwrap().into_iter().last().unwrap().1;
        assert_eq!(<&str>::try_from(&*record["id"]).unwrap(), job);
        assert_eq!(<&str>::try_from(&*record["status"]).unwrap(), "ok");
        let index = world.lock().unwrap().reread();
        let systems: Vec<String> = index.all().iter().map(|e| e.system.clone()).collect();
        assert_eq!(systems, ["nes"], "the index gains the chosen group only");
        assert_eq!(
            iface.scan_result_reply(&scan).0,
            "not-found",
            "the import took the scan"
        );

        // A scan dropped after the checks, before the job: not-found, and no job starts.
        let (first, _) = iface.scans().start("v1", now).unwrap();
        iface
            .scans()
            .finish(&first, crate::scan::Summary::ended("ok", ""), now);
        let args: HashMap<String, OwnedValue> = [("scan", Value::from(first.clone()))]
            .into_iter()
            .map(|(k, v)| (k.to_owned(), OwnedValue::try_from(v).unwrap()))
            .collect();
        let parsed = iface.import_check("v1", "p1", &args).unwrap();
        iface.scans().start("v1", now).unwrap();
        let jobs_before = iface.jobs().list().unwrap().len();
        let refused = launch_import(
            &iface.jobs(),
            &iface.scans(),
            &shared,
            ("v1", "p1", "STICK"),
            parsed,
            |_| -> ImportByScan { unreachable!("no job starts") },
        );
        assert_eq!(refused.err(), Some(Status::NotFound));
        assert_eq!(iface.jobs().list().unwrap().len(), jobs_before);
    }
}
