//! org.ruyaos.GameData1 on D-Bus. Thin adapter: the rules live in `collection.rs`, `index.rs`,
//! `layout.rs`, `ruya-fd-door`, `mover.rs`, `manage.rs`, `settings.rs`, `jobs.rs`, `import.rs`,
//! `volume.rs`, `scan.rs` and `art.rs`; this file converts the filters, the records and the id
//! lists, runs Delete, FixMatch, SetSystem, DeleteArtwork and an import's or a scan's start off the bus's
//! executor, starts an import
//! job's or a scan's thread, and sends `EntriesChanged` (the identification's and an import's too,
//! from their threads: `announce`; and what a drive that came or went changed, with
//! `LocationsChanged`: `announce_locations`), `JobChanged` (`announce_job`, paced by `jobs::announcer`),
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

use ruya_fd_door::open::ViewOpener;
use ruya_ids::ArtRole;
use ruya_jobs::record::{ROM_CHECK, ROM_IMPORT, ROM_MOVE, STATUS_FAILED};
use ruya_systems::Systems;

use crate::art::{ArtStore, Tokens};
use crate::changes::ChangedIds;
use crate::check;
use crate::check_job::{self, CheckJob};
use crate::collection::{self, Candidate, Collection, Location, Shared, SystemCount};
use crate::fsio::{CollectionDir, StateDir};
use crate::ident::{self, Tables};
use crate::import::{self, HelperRun, ImportArgs, ImportIo};
use crate::index::{Entry, EntryState, Filter, ManageFilter, Place, INTERNAL_LOCATION};
use crate::jobs::{
    now_secs, on_own_thread, Change, Jobs, JOBS_FILE, JOBS_FORMAT, REASON_COLLECTION, REASON_HELPER,
};
use crate::location_changes::{self, Added, DriveRow, Found};
#[cfg(target_os = "linux")]
use crate::locations::EntryDoors;
use crate::locations::{self, DriveSource, MediaDrives, Mounted, News, Reach};
use crate::manage::{self, Fix};
use crate::marks::Holder;
use crate::missed::Missed;
use crate::move_job::{self, Asked, Counted, MoveJob};
use crate::refusals::NamedProblem;
use crate::relocate::Limits;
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
    free_bytes: Arc<FreeBytes>,
    /// What Delete, FixMatch and SetSystem write.
    folders: Folders,
    /// OpenEntry's (Linux only, above).
    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    opener: Arc<ViewOpener>,
    /// The jobs (Import, Move, ListJobs, CancelJob), shared with each job's thread.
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
            free_bytes: Arc::new(free_bytes),
            folders,
            opener: Arc::new(opener),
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

    /// The jobs, for the announcer (`Jobs::on_change`).
    pub fn jobs(&self) -> Arc<Jobs> {
        Arc::clone(&self.jobs)
    }

    /// Where the imports find their folders (the media folder, for the follow of Devices1).
    pub fn places(&self) -> &ImportPlaces {
        &self.places
    }

    /// The drives the locations are on, for the thread that looks for them (`locations::run`) and
    /// the calls that open one.
    pub fn drives(&self) -> MediaDrives {
        MediaDrives {
            media: self.places.media.clone(),
            collection: self.folders.collection.clone(),
        }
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
        check_owned_volume(volume, owner)?;
        let args = import_args_of(args, self.read()?.systems_file())?;
        if let Some(scan) = &args.scan {
            self.scans.claim(scan, volume, Instant::now())?;
        }
        self.read()?.index()?;
        if self.jobs.busy()? {
            return Err(Status::Busy);
        }
        Ok(args)
    }

    /// AddLocation's checks before Devices1 is asked: the volume id and the owner as Import's, `args`
    /// without a key, an index that could not be read (`Failed`), a job that runs (`Busy`).
    pub fn add_location_check(
        &self,
        volume: &str,
        owner: &str,
        args: &HashMap<String, OwnedValue>,
    ) -> Result<(), Status> {
        check_owned_volume(volume, owner)?;
        no_args_yet(args)?;
        self.read()?.index()?;
        if self.jobs.busy()? {
            return Err(Status::Busy);
        }
        Ok(())
    }

    /// Move's checks, and what it moves (`move_job::asked`), all in memory; `None` when every entry of the
    /// filter is at `location` already, `Unavailable` when none of them can be moved now and `InUse` when one is
    /// open. Whether there is room for them is asked right before the job (`launch_move`). An empty owner is
    /// `NotAllowed`; an owner that is not a profile id, a key
    /// in `args`, a filter off ManageList's rules and a location of neither form `InvalidArgument`; a job
    /// that runs `Busy`.
    pub fn move_check(
        &self,
        filter: &HashMap<String, OwnedValue>,
        location: &str,
        owner: &str,
        args: &HashMap<String, OwnedValue>,
    ) -> Result<Option<Asked>, Status> {
        check_owner(owner)?;
        no_args_yet(args)?;
        let filter = manage_filter_of(filter)?;
        let asked = move_job::asked(&*self.read()?, &filter, location)?;
        if let Some(asked) = &asked {
            asked.check_closed(self.collection.marks())?;
        }
        if self.jobs.busy()? {
            return Err(Status::Busy);
        }
        Ok(asked)
    }

    /// CountMove: (status, entries, bytes, need, away, readonly, from), `move_job::counted` of ManageList's filter;
    /// the numbers are 0 and `from` "" with another status than "ok". In memory, as `move_check`.
    pub fn count_move_reply(
        &self,
        filter: &HashMap<String, OwnedValue>,
        location: &str,
    ) -> (String, u32, u64, u64, u32, u32, String) {
        let counted = manage_filter_of(filter)
            .and_then(|filter| move_job::counted(&*self.read()?, &filter, location));
        let (status, c) = match counted {
            Ok(counted) => (Status::Ok, counted),
            Err(status) => (status, Counted::default()),
        };
        let status = status.as_str().to_owned();
        (
            status, c.entries, c.bytes, c.need, c.away, c.readonly, c.from,
        )
    }

    /// Move, after its checks: what starts its job, blocking for the job table's write.
    fn move_start(&self) -> MoveStart {
        MoveStart {
            shared: self.shared(),
            jobs: self.jobs(),
            folders: self.folders.clone(),
            drives: self.drives(),
            free_bytes: Arc::clone(&self.free_bytes),
        }
    }

    /// AddLocation on `volumes` for the profile `owner`, after its checks: the reply (the status, the
    /// location's id and its check's), and what to announce, also of a location whose check did not start.
    /// Blocking, for as long as the drive takes; the check goes on by itself, and `announce` is told the ids
    /// of each of its batches.
    fn add_location_on(
        &self,
        announce: impl Fn(Vec<String>) + Send + 'static,
    ) -> impl FnOnce(&[Volume], &str, &str) -> ((String, String, String), News) + Send {
        let start = CheckStart {
            shared: self.shared(),
            jobs: self.jobs(),
            state: self.folders.state.clone(),
            drives: self.drives(),
            socket: self.places.socket.clone(),
        };
        move |volumes, volume, owner| {
            let mut announce = Some(announce);
            let mut check = |place: &Place, at, found| {
                // Called once at most.
                let announce = announce.take().ok_or(Status::Failed)?;
                launch_check(start.clone(), owner, place, at, found, announce).map(|(job, _)| job)
            };
            let media = &start.drives.media;
            let added = location_changes::candidate(volumes, media, volume).and_then(|v| {
                let mut store = open_state("AddLocation", &start.state)?;
                let (shared, jobs) = (&start.shared, &start.jobs);
                location_changes::add(shared, jobs, &start.drives, &mut store, &v, &mut check)
            });
            added_reply(added)
        }
    }

    /// RemoveLocation: the status and what to announce. Blocking, as `delete_reply`.
    pub fn remove_location_reply(
        &self,
        location: &str,
        args: &HashMap<String, OwnedValue>,
    ) -> (String, News) {
        remove_location_in(
            &self.collection,
            &self.jobs,
            &self.art,
            &self.folders,
            location,
            args,
        )
    }

    /// LocationDrives of Devices1's `volumes`.
    pub fn location_drives_reply(&self, volumes: &[Volume]) -> (String, Vec<Dict>) {
        reply(self.read().and_then(|c| {
            let rows = location_changes::drives(&c, volumes, &self.places.media)?;
            Ok(rows.iter().map(location_drive_record).collect())
        }))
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

    /// What a change of the drives or of the locations changed: `LocationsChanged` when one is there
    /// now or not, was added or removed, and one `EntriesChanged` with every entry it changed.
    pub async fn announce_locations(emitter: &SignalEmitter<'_>, news: News) {
        if news.locations {
            if let Err(e) = Self::locations_changed(emitter).await {
                eprintln!("ruya-gamedata: LocationsChanged not sent: {e}");
            }
        }
        Self::announce(emitter, news.entries).await;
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

    /// `EntriesChanged` for what a job, a Delete, a FixMatch, a SetSystem or arrived pictures
    /// changed (each set's id once), as `ChangedIds::signal` caps it; nothing is sent when nothing
    /// changed.
    pub async fn announce(emitter: &SignalEmitter<'_>, ids: ChangedIds) {
        let Some(ids) = ids.signal() else {
            return;
        };
        let (added, removed) = (&ids.added, &ids.removed);
        let sent = Self::entries_changed(emitter, added, removed, &ids.changed, &ids.behind);
        if let Err(e) = sent.await {
            eprintln!("ruya-gamedata: EntriesChanged not sent: {e}");
        }
    }

    /// Delete: the status and the ids removed (`manage::delete` on the opened folders). Blocking
    /// (the bus method runs it off the executor).
    pub fn delete_reply(&self, ids: &[String]) -> (String, Vec<String>) {
        delete_in(
            &self.collection,
            &self.art,
            &self.folders,
            &self.drives(),
            ids,
        )
    }

    /// DeleteArtwork: the status and the entries whose art it removed (for
    /// EntriesChanged). Blocking, as `delete_reply`.
    pub fn delete_artwork_reply(&self) -> (String, ChangedIds) {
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
        set_system_in(
            &self.collection,
            &self.art,
            &self.folders,
            &self.drives(),
            ids,
            system,
        )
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
            let record = |e| entry_record(e, &art, c.reach(e));
            Ok(page.into_iter().map(record).collect())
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
            let record = |e| manage_record(e, &art, c.reach(e));
            Ok(page.into_iter().map(record).collect())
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

    /// ListLocations (`locations_in`). Blocking, as `delete_reply`: it asks the drives.
    pub fn locations_reply(&self) -> (String, Vec<Dict>) {
        locations_in(&self.collection, &self.free_bytes, &self.drives())
    }
}

/// ListLocations: the free space is read with no lock held, the collection's by one statvfs and that
/// of each drive that can be written by opening it.
fn locations_in(
    shared: &Shared,
    free_bytes: &FreeBytes,
    drives: &impl DriveSource,
) -> (String, Vec<Dict>) {
    let free = free_bytes();
    let located = || {
        let writable = shared.read()?.writable_drives();
        let on_drives: HashMap<String, u64> = writable
            .into_iter()
            .filter_map(|(id, at)| Some((id, locations::free_on(drives, &at)?)))
            .collect();
        let locations = shared.read()?.locations(free, &on_drives)?;
        Ok(locations.iter().map(location_record).collect())
    };
    reply(located())
}

/// AddLocation's reply, and what to announce: the location whose check did not start is there all the same.
fn added_reply(added: Result<Added, Status>) -> ((String, String, String), News) {
    let refused = |status: Status| (status.as_str().to_owned(), String::new(), String::new());
    match added {
        Ok(added) => match added.job {
            Ok(job) => (
                (Status::Ok.as_str().to_owned(), added.location, job),
                added.news,
            ),
            Err(why) => {
                eprintln!(
                    "ruya-gamedata: AddLocation: the location is added, its check does not start: {}",
                    why.as_str()
                );
                (refused(Status::Failed), added.news)
            }
        },
        Err(status) => (refused(status), News::default()),
    }
}

fn remove_location_in(
    shared: &Shared,
    jobs: &Jobs,
    art: &ArtStore,
    folders: &Folders,
    location: &str,
    args: &HashMap<String, OwnedValue>,
) -> (String, News) {
    let removed = no_args_yet(args).and_then(|()| {
        let mut store = open_state("RemoveLocation", &folders.state)?;
        location_changes::remove(shared, jobs, &mut store, art, location)
    });
    reply(removed)
}

/// The service's state folder, opened for `what`; `Failed` (logged) when it does not open.
fn open_state(what: &str, state: &std::path::Path) -> Result<StateDir, Status> {
    StateDir::open(state).map_err(|e| {
        eprintln!("ruya-gamedata: {what}: the state does not open: {e}");
        Status::Failed
    })
}

/// A call for the profile `owner`: an empty one is `NotAllowed`, one that is not a profile id
/// `InvalidArgument`.
fn check_owner(owner: &str) -> Result<(), Status> {
    match owner {
        "" => Err(Status::NotAllowed),
        _ if !ruya_ids::valid_profile_id(owner) => Err(Status::InvalidArgument),
        _ => Ok(()),
    }
}

/// A call for the profile `owner` ([`check_owner`]) on the volume `volume`: an id that is not of its form
/// is `InvalidArgument`.
fn check_owned_volume(volume: &str, owner: &str) -> Result<(), Status> {
    check_owner(owner)?;
    match collection::valid_volume_id(volume) {
        true => Ok(()),
        false => Err(Status::InvalidArgument),
    }
}

/// The `args` of a call that knows no key yet (ADR-048 A42.1): any is `InvalidArgument`.
fn no_args_yet(args: &HashMap<String, OwnedValue>) -> Result<(), Status> {
    match args.is_empty() {
        true => Ok(()),
        false => Err(Status::InvalidArgument),
    }
}

fn delete_in(
    shared: &Shared,
    art: &ArtStore,
    folders: &Folders,
    drives: &MediaDrives,
    ids: &[String],
) -> (String, Vec<String>) {
    reply(folders.change("Delete", |fs, store| {
        manage::delete(shared, fs, drives, store, art, ids)
    }))
}

/// DeleteArtwork (`ArtStore::delete_all`): the entries of the index whose art was removed (an
/// orphan's art, kept by a start whose index did not read cleanly, is no entry to announce; none
/// when the index cannot be read), and "failed" when the folder did not read or a file stayed.
/// The missed covers are forgotten first, and the cover fetch is woken after (ADR-048 A14,
/// RUY-1450 decision 7: with artwork on the art downloads again; off, the fetch does nothing).
fn delete_artwork_in(shared: &Shared, art: &ArtStore, missed: &Missed) -> (String, ChangedIds) {
    missed.clear();
    let (mut removed, done) = art.delete_all();
    shared.wake_art_all();
    match shared.read().and_then(|c| {
        let index = c.index()?;
        removed.retain(|id| index.get(id).is_some());
        Ok(())
    }) {
        Ok(()) => {}
        Err(_) => removed = ChangedIds::default(),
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
    drives: &MediaDrives,
    ids: &[String],
    system: &str,
) -> (String, Vec<Dict>, Vec<String>) {
    let (status, done) = reply(folders.change("SetSystem", |fs, store| {
        set_system(shared, art, fs, drives, store, ids, system)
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

/// `EntriesChanged` for `ids` ([`GameDataIface::announce`]) from a job's own thread.
fn announce_blocking(connection: &zbus::Connection, ids: ChangedIds) {
    match SignalEmitter::new(connection, OBJECT_PATH) {
        Ok(emitter) => futures_lite::future::block_on(GameDataIface::announce(&emitter, ids)),
        Err(e) => eprintln!("ruya-gamedata: EntriesChanged not sent: {e}"),
    }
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
        (found, owner),
        args,
        move |job| HelperRun {
            drive,
            stage: places.stage,
            job: job.to_owned(),
            socket: places.socket,
            folders,
            helper_uid,
            since: Instant::now(),
            added: Box::new(move |added| {
                let added = added.to_vec();
                announce_blocking(
                    &connection,
                    ChangedIds {
                        added,
                        ..ChangedIds::default()
                    },
                );
            }),
        },
    );
    launched.map(|(job, _)| job)
}

/// An import once its volume is open, for this owner: the held
/// `scan` of `args` is taken first, so one dropped since `import_check` (a new Scan or an unplug
/// while Devices1 was asked) is `NotFound` and no job starts (A16 point 7); then the job starts, its
/// `bytes_total` what the scan found of the chosen groups, and
/// runs on its own thread over the `io` made for its id (`import::run`), for exactly
/// `args.wanted`, the groups the helper is asked for and the mover takes. A job refused after the
/// take (two imports at once, both past `import_check`'s read of the table: accepted, as both
/// checks only read) leaves the scan taken: the shell scans again. The thread's handle (tests
/// wait on it).
fn launch_import<I: ImportIo + Send + 'static>(
    jobs: &Arc<Jobs>,
    scans: &Scans,
    shared_of_job: &Arc<Shared>,
    (volume, owner): (&Volume, &str),
    args: ImportArgs,
    io: impl FnOnce(&str) -> I,
) -> Result<(String, std::thread::JoinHandle<()>), Status> {
    // Without a scan nobody knows how much there is to copy: 0.
    let mut to_stage = 0;
    if let Some(scan) = &args.scan {
        to_stage = scans
            .take(scan, volume, &args.wanted, Instant::now())
            .map_err(|status| {
                eprintln!(
                    "ruya-gamedata: Import: scan {scan} is no longer held ({})",
                    status.as_str()
                );
                Status::NotFound
            })?;
    }
    let title = volume.title();
    let (job, control) = jobs.start(
        ROM_IMPORT,
        owner,
        (&title, INTERNAL_LOCATION),
        to_stage,
        now_secs(),
    )?;
    let mut run = io(&job);
    let (jobs_run, shared, id) = (Arc::clone(jobs), Arc::clone(shared_of_job), job.clone());
    let (wanted, fs_uuid) = (args.wanted, volume.fs_uuid.clone());
    let work = move || {
        import::run(
            &mut run,
            &shared,
            &jobs_run,
            (&id, &control),
            &fs_uuid,
            &wanted,
            &now_secs,
        )
    };
    let thread = on_own_thread(jobs, shared_of_job, ("import", &job), REASON_HELPER, work)?;
    Ok((job, thread))
}

/// What a move's thread needs.
struct MoveStart {
    shared: Arc<Shared>,
    jobs: Arc<Jobs>,
    folders: Folders,
    drives: MediaDrives,
    free_bytes: Arc<FreeBytes>,
}

/// Start the move `asked` for `owner`, when the target has the room for it, as a job on its own thread ([`MoveJob`]); `announce` is told the ids
/// of each batch. The job's id, and the thread's handle (tests wait on it). Blocking for the job table's write
/// (the bus method runs it off the executor).
fn launch_move(
    start: MoveStart,
    owner: &str,
    asked: Asked,
    announce: impl Fn(Vec<String>) + Send + 'static,
) -> Result<(String, std::thread::JoinHandle<()>), Status> {
    asked.check_room(&start.drives, &*start.free_bytes)?;
    let (shared, jobs) = (Arc::clone(&start.shared), Arc::clone(&start.jobs));
    let (job, control) = jobs.start(ROM_MOVE, owner, asked.goes(), asked.bytes(), now_secs())?;
    let id = job.clone();
    let work = move || {
        let run = start.folders.change("Move", |fs, store| {
            let job = MoveJob {
                shared: &start.shared,
                jobs: &start.jobs,
                id: &id,
                control: &control,
                fs,
                drives: &start.drives,
                store,
                free_bytes: &*start.free_bytes,
                announce: &announce,
                limits: Limits::SERVICE,
            };
            job.run(asked, &now_secs);
            Ok(())
        });
        if run.is_err() {
            let reason = REASON_COLLECTION;
            start.jobs.finish(&id, STATUS_FAILED, reason, now_secs());
        }
    };
    let thread = on_own_thread(&jobs, &shared, ("move", &job), REASON_COLLECTION, work)?;
    Ok((job, thread))
}

/// What a check's start needs off the bus's executor.
#[derive(Clone)]
struct CheckStart {
    shared: Arc<Shared>,
    jobs: Arc<Jobs>,
    state: PathBuf,
    drives: MediaDrives,
    /// The import helper's socket.
    socket: PathBuf,
}

/// Start the check of what was `found` at the location `place`, on the drive attached as `at`, for `owner`,
/// as [`launch_move`] starts a move.
fn launch_check(
    start: CheckStart,
    owner: &str,
    place: &Place,
    at: Mounted,
    found: Found,
    announce: impl Fn(Vec<String>) + Send + 'static,
) -> Result<(String, std::thread::JoinHandle<()>), Status> {
    let (shared, jobs) = (Arc::clone(&start.shared), Arc::clone(&start.jobs));
    let goes = (place.name.as_str(), place.id.as_str());
    let (job, control) = jobs.start(ROM_CHECK, owner, goes, 0, now_secs())?;
    let asked = check_job::Asked {
        location: place.id.clone(),
        at,
        found,
    };
    let id = job.clone();
    let work = move || {
        let Ok(mut store) = open_state("a check", &start.state) else {
            let reason = REASON_COLLECTION;
            start.jobs.finish(&id, STATUS_FAILED, reason, now_secs());
            return;
        };
        let run = CheckJob {
            shared: &start.shared,
            jobs: &start.jobs,
            id: &id,
            control: &control,
            drives: &start.drives,
            store: &mut store,
            announce: &announce,
            limits: check_job::Limits::SERVICE,
            index_cap: crate::index::MAX_INDEX,
        };
        let mut ask = |home: &ruya_fs::Dir, sets, systems: &Systems, told: &mut check::Told<'_>| {
            check::ask(&start.socket, &control, home, sets, systems, told)
        };
        run.run(&mut ask, asked, &now_secs);
    };
    let thread = on_own_thread(&jobs, &shared, ("rom-check", &job), REASON_COLLECTION, work)?;
    Ok((job, thread))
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
    let (found, drive, _) = open_volume("Scan", &start.places, &start.folders, volumes, id)?;
    let (scan_id, control) = start.scans.start(found, Instant::now())?;
    let fs_uuid = found.fs_uuid.clone();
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
                (&thread_id, &control),
                &fs_uuid,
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

/// The `Entry` record `ListEntries` serves, with the tokens `art` holds for it and whether it can be
/// opened now (`Collection::reach`; public for the contract test).
pub fn entry_record(e: &Entry, art: &Tokens, reach: Reach) -> Dict {
    let mut record = shared_record(e, art, reach);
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
fn shared_record(e: &Entry, art: &Tokens, reach: Reach) -> Dict {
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
        ("available", Value::from(reach.is_here())),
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
/// for the contract test). `match` is the matched row's sha1 ("" when unidentified); `missing` names
/// every member of an entry whose folder is gone from its drive, and none of one whose drive is away.
pub fn manage_record(e: &Entry, art: &Tokens, reach: Reach) -> Dict {
    let mut record = shared_record(e, art, reach);
    let missing: Vec<String> = match reach {
        Reach::Gone => e.members.iter().map(|m| m.name.clone()).collect(),
        Reach::Here | Reach::Away => Vec::new(),
    };
    record.extend(dict([
        ("location", Value::from(e.location().to_owned())),
        ("match", Value::from(e.match_id().to_owned())),
        ("added", Value::from(e.added)),
        ("missing", Value::from(missing)),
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
        ("read_only", Value::from(l.read_only)),
        ("entries", Value::from(l.entries)),
        ("needs_system", Value::from(l.needs_system)),
        ("bytes", Value::from(l.bytes)),
        ("free", Value::from(l.free)),
    ])
}

/// The `LocationDrive` record `LocationDrives` serves (public for the contract test).
pub fn location_drive_record(d: &DriveRow) -> Dict {
    dict([
        ("volume", Value::from(d.volume.clone())),
        ("location", Value::from(d.location.clone())),
        ("state", Value::from(d.state.as_str())),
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
        ("duplicates", Value::from(row.duplicates)),
        ("room", Value::from(row.room)),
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

/// The unique bus name of the caller.
fn caller_of<'h>(header: &'h zbus::message::Header<'_>) -> &'h str {
    header.sender().map_or("", |name| name.as_str())
}

/// For whom OpenEntry opens: `None` for "".
#[cfg(target_os = "linux")]
fn holder_of(header: &zbus::message::Header<'_>, token: &str) -> Result<Option<Holder>, Status> {
    match token {
        "" => Ok(None),
        token => Holder::new(caller_of(header), token).map(Some),
    }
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

            fn count_move(
                &self,
                filter: HashMap<String, OwnedValue>,
                location: String,
            ) -> (String, u32, u64, u64, u32, u32, String) {
                self.count_move_reply(&filter, &location)
            }

            /// In memory alone.
            fn set_held(
                &self,
                #[zbus(header)] header: zbus::message::Header<'_>,
                holder: String,
                ids: Vec<String>,
            ) -> String {
                let set = Holder::new(caller_of(&header), &holder)
                    .and_then(|holder| self.collection.set_held(holder, ids));
                reply(set).0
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

            /// Off the executor (`blocking::unblock`): a drive can be slow to say what is free.
            async fn list_locations(&self) -> (String, Vec<Dict>) {
                let (shared, free, drives) =
                    (self.shared(), Arc::clone(&self.free_bytes), self.drives());
                blocking::unblock(move || locations_in(&shared, &free, &drives)).await
            }

            /// From Devices1's records, asked once: no drive is opened.
            async fn location_drives(
                &self,
                #[zbus(connection)] connection: &zbus::Connection,
            ) -> (String, Vec<Dict>) {
                match crate::devices::list_volumes(connection).await {
                    Ok(volumes) => self.location_drives_reply(&volumes),
                    Err(e) => {
                        eprintln!("ruya-gamedata: LocationDrives: Devices1's volumes are not read: {e}");
                        (Status::Failed.as_str().to_owned(), Vec::new())
                    }
                }
            }

            /// Off the executor after its checks and one `ListVolumes` of Devices1; announced, then
            /// answered. The check's thread announces each batch.
            async fn add_location(
                &self,
                #[zbus(connection)] connection: &zbus::Connection,
                #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
                volume: String,
                owner: String,
                args: HashMap<String, OwnedValue>,
            ) -> (String, String, String) {
                let refused = |status: Status| (status.as_str().to_owned(), String::new(), String::new());
                if let Err(status) = self.add_location_check(&volume, &owner, &args) {
                    return refused(status);
                }
                let volumes = match crate::devices::list_volumes(connection).await {
                    Ok(volumes) => volumes,
                    Err(e) => {
                        eprintln!("ruya-gamedata: AddLocation: Devices1's volumes are not read: {e}");
                        return refused(Status::NotFound);
                    }
                };
                let connection = connection.clone();
                let add = self.add_location_on(move |added| {
                    announce_blocking(&connection, ChangedIds { added, ..ChangedIds::default() });
                });
                let (reply, news) =
                    blocking::unblock(move || add(&volumes, &volume, &owner)).await;
                Self::announce_locations(&emitter, news).await;
                reply
            }

            /// As `fix_match`.
            async fn remove_location(
                &self,
                #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
                location: String,
                args: HashMap<String, OwnedValue>,
            ) -> String {
                let (shared, jobs, art) = (self.shared(), self.jobs(), self.art());
                let folders = self.folders.clone();
                let (status, news) = blocking::unblock(move || {
                    remove_location_in(&shared, &jobs, &art, &folders, &location, &args)
                })
                .await;
                Self::announce_locations(&emitter, news).await;
                status
            }

            /// Starts a move job (`launch_move`, off the executor for the job table's write) after
            /// `move_check`; its id, "" when there is nothing to move or with another status. The thread
            /// announces each batch.
            #[zbus(name = "Move")]
            async fn move_entries(
                &self,
                #[zbus(connection)] connection: &zbus::Connection,
                filter: HashMap<String, OwnedValue>,
                location: String,
                owner: String,
                args: HashMap<String, OwnedValue>,
            ) -> (String, String) {
                let asked = match self.move_check(&filter, &location, &owner, &args) {
                    Ok(Some(asked)) => asked,
                    Ok(None) => return reply(Ok(String::new())),
                    Err(status) => return reply(Err(status)),
                };
                let start = self.move_start();
                let connection = connection.clone();
                let announce = move |changed| {
                    announce_blocking(&connection, ChangedIds { changed, ..ChangedIds::default() });
                };
                let start = move || launch_move(start, &owner, asked, announce).map(|(job, _)| job);
                reply(blocking::unblock(start).await)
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
                Self::announce(&emitter, ChangedIds { changed, ..ChangedIds::default() }).await;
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
                let drives = self.drives();
                let (status, kept, filed) = blocking::unblock(move || {
                    set_system_in(&shared, &art, &folders, &drives, &ids, &system)
                })
                .await;
                Self::announce(&emitter, ChangedIds { changed: filed, ..ChangedIds::default() }).await;
                (status, kept)
            }

            /// As `fix_match`: the removed ids are announced, then answered.
            async fn delete(
                &self,
                #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
                ids: Vec<String>,
            ) -> (String, Vec<String>) {
                let (shared, art, folders) = (self.shared(), self.art(), self.folders.clone());
                let drives = self.drives();
                let reply = blocking::unblock(move || {
                    delete_in(&shared, &art, &folders, &drives, &ids)
                })
                .await;
                let removed = reply.1.clone();
                Self::announce(&emitter, ChangedIds { removed, ..ChangedIds::default() }).await;
                reply
            }

            /// Removes every art file off the executor, then announces the entries whose art
            /// went.
            async fn delete_artwork(
                &self,
                #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
            ) -> String {
                let (shared, art, missed) = (self.shared(), self.art(), self.missed());
                let (status, removed) =
                    blocking::unblock(move || delete_artwork_in(&shared, &art, &missed)).await;
                Self::announce(&emitter, removed).await;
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

            /// A location's drive came, went or was mounted again (`announce_locations`).
            #[zbus(signal)]
            async fn locations_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

            /// The collection changed (`announce`): an import added sets, a Delete removed some, a
            /// FixMatch changed one, a SetSystem filed some, a move moved a batch, pictures arrived or went, a drive came or
            /// went; at most
            /// `MAX_SIGNAL_IDS` ids, else all four empty.
            #[zbus(signal)]
            async fn entries_changed(
                emitter: &SignalEmitter<'_>,
                added: &[String],
                removed: &[String],
                changed: &[String],
                behind: &[String],
            ) -> zbus::Result<()>;

            $($linux_only)*
        }
    };
}

#[cfg(target_os = "linux")]
gamedata_interface! {
    /// The fds are dropped (closed) once the reply is sent: the service keeps none. Off the executor
    /// (`blocking::unblock`): a drive can be slow.
    async fn open_entry(
        &self,
        #[zbus(header)] header: zbus::message::Header<'_>,
        id: String,
        holder: String,
    ) -> (String, Vec<(String, zbus::zvariant::OwnedFd)>) {
        let holder = match holder_of(&header, &holder) {
            Ok(holder) => holder,
            Err(status) => return (status.as_str().to_owned(), Vec::new()),
        };
        let doors = EntryDoors {
            view: Arc::clone(&self.opener),
            drives: self.drives(),
        };
        let shared = self.shared();
        match blocking::unblock(move || shared.open_entry(&doors, &id, holder.as_ref())).await {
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
        fn millis(&self) -> u64 {
            0
        }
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

    fn stick() -> Volume {
        crate::testsupport::volume("v1", "6257-3969", "STICK")
    }

    /// The job that `started` for p1, the only one, once its thread is over: what its record has under `keys`.
    fn ended<const N: usize>(
        iface: &GameDataIface,
        started: Result<(String, std::thread::JoinHandle<()>), Status>,
        keys: [&str; N],
    ) -> [String; N] {
        let (id, thread) = started.unwrap();
        thread.join().unwrap();
        let listed = iface.jobs().list().unwrap();
        let [(owner, record)] = &listed[..] else {
            panic!("one job: {listed:?}")
        };
        let text = |key: &str| <&str>::try_from(&*record[key]).unwrap().to_owned();
        assert_eq!((owner.as_str(), text("id")), ("p1", id));
        keys.map(text)
    }

    /// Move, the path the bus method takes from its checks on: the job is in the table with its owner and
    /// its title when the call is answered, a second one is `Busy`, and its thread ends it when the collection does
    /// not open and when the target's drive is gone by then.
    #[test]
    fn a_move_is_a_job_that_its_thread_ends() {
        use crate::testsupport::PLACE;
        for (has_folder, reason) in [(false, REASON_COLLECTION), (true, "drive-gone")] {
            let state = tempfile::tempdir().unwrap();
            if has_folder {
                std::fs::create_dir(state.path().join("roms")).unwrap();
            }
            let iface = iface_in(state.path());
            let doc =
                crate::index::tests::doc(&[crate::index::tests::entry_json(1, "nes", "A", 1)]);
            let index = crate::index::Index::parse(&doc, &crate::testsupport::systems());
            let asked = Asked {
                entries: index.unwrap().0.all().to_vec(),
                target: Some(PLACE.to_owned()),
                title: "STICK".to_owned(),
                need: 0,
                on: None,
            };
            let announce = |_: Vec<String>| panic!("nothing moved");
            let start = launch_move(iface.move_start(), "p1", asked, announce);
            let words = ended(
                &iface,
                start,
                ["kind", "title", "state", "status", "reason"],
            );
            assert_eq!(words, ["rom-move", "STICK", "finished", "failed", reason]);
        }
    }

    /// Move's checks see what is open: SetHeld of the game a move would take, and of none.
    #[test]
    fn a_move_of_an_open_game_is_refused_by_the_call() {
        use crate::testsupport::{id, PLACE};
        let state = tempfile::tempdir().unwrap();
        let iface = iface_in(state.path());
        let doc = crate::index::tests::doc(&[crate::index::tests::entry_json(1, "nes", "A", 2)])
            .replacen(
                '{',
                &format!(
                    r#"{{"locations": [{{"id": "{PLACE}", "name": "STICK", "fs_uuid": "{}"}}], "#,
                    crate::testsupport::PLACE_UUID
                ),
                1,
            );
        let index = crate::index::Index::parse(&doc, &crate::testsupport::systems());
        let collection = Collection::new(crate::testsupport::systems(), Ok(index.unwrap().0));
        let iface = GameDataIface {
            collection: Arc::new(Shared::new(collection)),
            ..iface
        };
        crate::testsupport::plug_into(&iface.collection);
        let none = HashMap::new();
        let check = || {
            iface
                .move_check(&none, PLACE, "p1", &none)
                .map(|a| a.is_some())
        };
        assert_eq!(check(), Ok(true));
        // The same game's CountMove: the bytes to show, then the room it needs.
        let (status, entries, bytes, need, ..) = iface.count_move_reply(&none, PLACE);
        assert_eq!((status.as_str(), entries, bytes), ("ok", 1, 10));
        let block = crate::locations::tests::DISK.block;
        // One of its two files is empty; the names of the two take two blocks.
        assert_eq!(need, (1 + 2 + 1 + 16) * block);
        let hold = |ids: Vec<String>| {
            let holder = Holder::new(":1.5", "one").unwrap();
            iface.collection.set_held(holder, ids).unwrap();
        };
        hold(vec![id(1)]);
        assert_eq!(check(), Err(Status::InUse));
        hold(vec![]);
        assert_eq!(check(), Ok(true));
    }

    /// A move that has no room where it goes (RUY-2307) is refused before there is a job.
    #[test]
    fn a_move_without_room_makes_no_job() {
        let state = tempfile::tempdir().unwrap();
        let iface = iface_in(state.path());
        let free = (5 << 30) - ruya_ids::ROM_RESERVE_BYTES;
        for (need, want, jobs) in [(free + 1, Err(Status::NoSpace), 0), (free, Ok(()), 1)] {
            let asked = Asked {
                entries: Vec::new(),
                target: None,
                title: String::new(),
                need,
                on: None,
            };
            let started = launch_move(iface.move_start(), "p1", asked, |_| ());
            let got = started.map(|(_, thread)| thread.join().unwrap());
            assert_eq!(got, want);
            assert_eq!(iface.jobs().list().unwrap().len(), jobs);
        }
    }

    /// AddLocation whose check does not start is `failed`, and the location is announced: it is there.
    #[test]
    fn a_location_whose_check_did_not_start_is_announced() {
        let news = News {
            locations: true,
            ..News::default()
        };
        let added = |job| {
            Ok(Added {
                location: "l".into(),
                news: news.clone(),
                job,
            })
        };
        let reply = |words: [&str; 3]| words.map(str::to_owned).into();
        let ok = (reply(["ok", "l", "job-1"]), news.clone());
        assert_eq!(added_reply(added(Ok("job-1".into()))), ok);
        let failed = (reply(["failed", "", ""]), news.clone());
        assert_eq!(added_reply(added(Err(Status::Busy))), failed);
        let refused = (reply(["read-only", "", ""]), News::default());
        assert_eq!(added_reply(Err(Status::ReadOnly)), refused);
    }

    /// AddLocation's check, as the bus method starts it: a job of its owner with the location's name and id,
    /// which its thread ends when the drive is gone by then.
    #[test]
    fn a_check_is_a_job_that_its_thread_ends() {
        use crate::testsupport::{PLACE, PLACE_UUID};
        let state = tempfile::tempdir().unwrap();
        let iface = iface_in(state.path());
        let start = CheckStart {
            shared: iface.shared(),
            jobs: iface.jobs(),
            state: iface.folders.state.clone(),
            drives: iface.drives(),
            socket: iface.places.socket.clone(),
        };
        let place = Place {
            id: PLACE.to_owned(),
            name: "STICK".to_owned(),
            fs_uuid: PLACE_UUID.to_owned(),
        };
        let at = Mounted {
            folder: "STICK".to_owned(),
            mount: 7,
        };
        let announce = |_: Vec<String>| panic!("nothing is filed");
        let started = launch_check(
            start.clone(),
            "p1",
            &place,
            at.clone(),
            Found::default(),
            announce,
        );
        let words = ended(
            &iface,
            started,
            ["kind", "title", "location", "status", "reason"],
        );
        assert_eq!(words, ["rom-check", "STICK", PLACE, "failed", "drive-gone"]);
        // While another job runs there is no second one.
        let _running = iface.jobs().start(ROM_IMPORT, "p1", ("", "internal"), 0, 0);
        let again = launch_check(start, "p1", &place, at, Found::default(), announce);
        assert_eq!(again.err(), Some(Status::Busy));
    }

    #[test]
    fn an_import_of_a_scan_asks_for_and_adds_only_the_chosen_systems() {
        use crate::testsupport::World;
        use ruya_romimport_wire::wire::{self, EntryKind, Message, Request};
        use zbus::zvariant::{OwnedValue, Value};
        let state = tempfile::tempdir().unwrap();
        let iface = iface_in(state.path());
        let now = Instant::now();
        let (scan, _) = iface.scans().start(&stick(), now).unwrap();
        let mut found = crate::scan::Summary::ended("ok", "");
        found.to_stage = [("nes".to_owned(), 500), (String::new(), 9000)].into();
        iface.scans().finish(&scan, found, now);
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
            (&stick(), "p1"),
            parsed,
            |_| io,
        )
        .unwrap();
        thread.join().unwrap();
        assert_eq!(
            *asked.lock().unwrap(),
            Some(Request::Import {
                wanted: Wanted::Only(vec!["nes".into()]),
                leave_out: false,
            }),
            "the helper is asked for the chosen systems only"
        );
        let record = iface.jobs().list().unwrap().into_iter().last().unwrap().1;
        assert_eq!(<&str>::try_from(&*record["id"]).unwrap(), job);
        assert_eq!(<&str>::try_from(&*record["status"]).unwrap(), "ok");
        assert_eq!(
            u64::try_from(&*record["bytes_total"]).unwrap(),
            500,
            "the job's total is what the scan found of the chosen systems"
        );
        let index = world.lock().unwrap().reread();
        let systems: Vec<String> = index.all().iter().map(|e| e.system.clone()).collect();
        assert_eq!(systems, ["nes"], "the index gains the chosen group only");
        assert_eq!(
            iface.scan_result_reply(&scan).0,
            "not-found",
            "the import took the scan"
        );

        // A scan dropped after the checks, before the job: not-found, and no job starts.
        let (first, _) = iface.scans().start(&stick(), now).unwrap();
        iface
            .scans()
            .finish(&first, crate::scan::Summary::ended("ok", ""), now);
        let args: HashMap<String, OwnedValue> = [("scan", Value::from(first.clone()))]
            .into_iter()
            .map(|(k, v)| (k.to_owned(), OwnedValue::try_from(v).unwrap()))
            .collect();
        let parsed = iface.import_check("v1", "p1", &args).unwrap();
        iface.scans().start(&stick(), now).unwrap();
        let jobs_before = iface.jobs().list().unwrap().len();
        let refused = launch_import(
            &iface.jobs(),
            &iface.scans(),
            &shared,
            (&stick(), "p1"),
            parsed,
            |_| -> ImportByScan { unreachable!("no job starts") },
        );
        assert_eq!(refused.err(), Some(Status::NotFound));
        assert_eq!(iface.jobs().list().unwrap().len(), jobs_before);
    }
}
