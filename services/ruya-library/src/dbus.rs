//! org.ruyaos.Library1 on D-Bus. Thin adapter: the rules live in `catalog.rs`, `view.rs`,
//! `games.rs`, `home.rs`, `profile_items.rs`, `runners.rs`, `controller.rs`, `play_with.rs`,
//! `views.rs` and `choices.rs`.

use std::collections::{BTreeSet, HashMap};
use std::path::{Path, PathBuf};
use std::sync::mpsc::Sender;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use zbus::interface;
use zbus::message::Header;
use zbus::names::BusName;
use zbus::object_server::{InterfaceRef, SignalEmitter};
use zbus::Connection;
use zbus::{OwnedVariant, Variant};

use ruya_flatpak::Installation;
use ruya_play_format::resolve::Override;
use ruya_profiles_client::Directory;
use ruya_systems::Systems;

use crate::added::{self, Added, Scope};
use crate::catalog::{self, Item, Scan};
use crate::choices::{self, Choices, Kept, ProfileState, Status};
use crate::controller::{self, Pads};
use crate::first_reads::Asked;
use crate::flatpak::AppLister;
use crate::games::{self, Game, GameChoices};
use crate::home::{Holders, Home, HomeLayout};
use crate::installed::{Announcer, App as InstalledApp, Builds, Installed};
use crate::pictures::{App, Icons};
use crate::play;
use crate::play_with::{self, Candidate, Choice, Key, Layer, Layers, Origin};
use crate::profile_items;
use crate::romlink;
use crate::runners::{self, Resolution, Runner};
use crate::view::{may_put, View};
use crate::views::{LibraryView, Views};

pub const BUS_NAME: &str = "org.ruyaos.Library1";
pub const OBJECT_PATH: &str = "/org/ruyaos/Library1";

pub type Dict = HashMap<String, OwnedVariant>;

/// What a scan needs; shared with the thread that runs it.
pub struct Sources {
    pub lister: Box<dyn AppLister>,
    /// The Flatpak installation whose `play.*` deployments carry the art and `play.json`
    /// (`/var/lib/flatpak`; a fixture folder in tests).
    pub play_root: PathBuf,
    /// The image's `.play` runners (`play::RUNNERS_DIR`; a fixture folder in tests).
    pub play_runners: PathBuf,
    /// Where each profile's runner choices are kept (`/var/lib/ruyaos/library`; a temporary
    /// folder in tests and with `--session`).
    pub choices_dir: PathBuf,
    /// The systems of `systems.toml` (read once at start): the systems a Play-with key may name
    /// and an emulator may declare. `None` when the file cannot be read: no system is known.
    pub systems: Option<Systems>,
}

pub struct LibraryIface {
    sources: Arc<Sources>,
    view: Mutex<View>,
    choices: Choices,
    /// When each item first showed up (`added.rs`); shared with the thread that stores it.
    added: Arc<Added>,
    /// The uid check of the root-only call (`view::may_put`); off only with `--session`.
    check_caller: bool,
    /// Asks the ROM reader (`main.rs`, its own thread) to read GameData1 again; `None` in tests.
    rom_reader: Option<Sender<()>>,
    /// Who is installed, for InstalledApps (`installed.rs`).
    installed: Arc<Installed>,
    /// Asks the icon worker (`pictures.rs`, on its own thread in `main.rs`) for a pass.
    icon_worker: Option<Sender<()>>,
    /// Told when a `reading` ends at the latest (`main.rs`, its own thread, which then calls
    /// `end_late_reads`); `None` in tests.
    late_reads: Option<Sender<Instant>>,
}

/// One scan of `sources`: the Flatpak items, and whether both installations were listed.
fn scan(sources: &Sources) -> Scan {
    catalog::scan_read(
        sources.lister.as_ref(),
        &sources.play_root,
        &sources.play_runners,
        sources.systems.as_ref(),
    )
}

/// The most ids one AppNames takes.
const MAX_NAMES: usize = 1000;

/// A row of InstalledApps: app id, installation, commit, maker.
type InstalledRow = (String, String, String, String);

/// An app as InstalledApps serves it; nobody as its maker is "", and so are both of an app whose
/// build cannot be told.
fn installed_row(app: InstalledApp) -> InstalledRow {
    let (commit, maker) = app.build.map_or_else(Default::default, |build| {
        (build.commit, build.maker.unwrap_or_default())
    });
    (app.id, app.installation.word().to_owned(), commit, maker)
}

/// One candidate of PlayWithCandidates: the app, whether Play uses it now (`chosen`) and, when it is
/// the system's default (what Play uses for a game with no choice of its own), where that comes
/// from (`default`: the Candidate record's `default` true and its `origin`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CandidateChoice {
    pub candidate: Candidate,
    pub chosen: bool,
    pub default: Option<Origin>,
}

/// What a Play with read (PlayWith, PlayWithCandidates) asks about: one ROM game, or a system's
/// default (`system:<id>`, ADR-048 A17.2). `candidates` are the apps that play its system and, for a
/// game, the ports made for it.
struct Subject {
    /// The ROM item (`rom:<entry-id>`); `None` for a system.
    item: Option<String>,
    system: String,
    candidates: Vec<Candidate>,
}

/// A Play with read before its answer: what it asks about and the two layers. The answer needs the
/// deployed builds of the apps the layers name for it (`apps`): a choice counts only for its build
/// (ADR-064 point 5).
struct Question {
    subject: Subject,
    all: Layer,
    mine: Layer,
}

impl Question {
    fn apps(&self) -> BTreeSet<String> {
        let subject = &self.subject;
        play_with::chosen_apps(
            &self.all,
            &self.mine,
            subject.item.as_deref(),
            &subject.system,
        )
    }

    fn layers<'a>(&'a self, builds: &'a Builds) -> Layers<'a> {
        Layers {
            all: &self.all,
            profile: &self.mine,
            builds,
        }
    }

    /// `PlayWith`'s answer: the app Play uses for the subject and where it comes from, the game's own
    /// resolution or for a system only its default (the system layers); `no_app` when nothing
    /// resolves.
    fn app(&self, builds: &Builds) -> Result<(String, Origin), Status> {
        let (subject, layers) = (&self.subject, self.layers(builds));
        match &subject.item {
            Some(item) => layers.resolve(item, &subject.system, &subject.candidates),
            None => layers.default_app(&subject.system, &subject.candidates),
        }
        .ok_or(Status::NoApp)
    }

    /// `PlayWithCandidates`' answer: the candidates, the one Play uses and the system's default marked
    /// with where it comes from.
    fn candidates(&self, builds: &Builds) -> Vec<CandidateChoice> {
        let chosen = self.app(builds).ok().map(|(app, _)| app);
        let subject = &self.subject;
        let default = self
            .layers(builds)
            .default_app(&subject.system, &subject.candidates);
        let choice = |c: &Candidate| CandidateChoice {
            chosen: chosen.as_deref() == Some(c.app.as_str()),
            default: default
                .as_ref()
                .filter(|(app, _)| *app == c.app)
                .map(|(_, origin)| *origin),
            candidate: c.clone(),
        };
        subject.candidates.iter().map(choice).collect()
    }
}

/// What a look at the installed apps changed (`LibraryIface::follow_apps`).
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Forgot {
    /// A profile's list: send `ItemsChanged`.
    pub items: bool,
    /// The profiles whose Home is another one: send each `HomeChanged`.
    pub homes: Vec<String>,
}

impl LibraryIface {
    /// Scans once, so the first `ListItems` has an answer. The root-only call checks the caller's uid.
    pub fn new(sources: Sources) -> Self {
        Self::with_clock(sources, added::system_clock)
    }

    /// `new` with `clock` (unix seconds, now) for the first-seen times of items (`added.rs`).
    pub fn with_clock(sources: Sources, clock: impl Fn() -> i64 + Send + Sync + 'static) -> Self {
        let first = scan(&sources);
        let iface = LibraryIface {
            choices: Choices::new(sources.choices_dir.clone()),
            added: Arc::new(Added::new(sources.choices_dir.clone()).with_clock(clock)),
            installed: Arc::new(Installed::new(
                &sources.play_root,
                Installation::Image.root(),
            )),
            sources: Arc::new(sources),
            view: Mutex::new(View::default()),
            check_caller: true,
            rom_reader: None,
            icon_worker: None,
            late_reads: None,
        };
        iface.take_scan(first);
        iface
    }

    /// The ROM reader's queue (RUY-144): Rescan asks it for a new read of the collection. The read
    /// runs on the reader's thread, never in the call.
    pub fn with_rom_reader(mut self, reader: Sender<()>) -> Self {
        self.rom_reader = Some(reader);
        self
    }

    /// Asks for a new read of the ROM collection (several asks before the reader wakes are one
    /// read). GameData1's `EntriesChanged` and its name's new owner ask too (`main.rs`
    /// `follow_gamedata`, RUY-1310): an import shows without a profile switch.
    fn want_roms(&self) {
        if let Some(reader) = &self.rom_reader {
            if reader.send(()).is_err() {
                eprintln!("ruya-library: the ROM reader has stopped");
            }
        }
    }

    /// Reads the image's apps for InstalledApps at `root` (tests).
    pub fn with_image_root(mut self, root: &Path) -> Self {
        self.installed = Arc::new(Installed::new(&self.sources.play_root, root));
        self
    }

    /// A look at the installed apps for the thread that watches the installation; `changed`:
    /// something happened there since the last one. When the list is news (at the start, and after an
    /// install, an update or a removal) the stored choices are brought in line with it first, and the
    /// caller then sends `InstalledAppsChanged` and what `Forgot` says. `None`: nothing to tell. A list
    /// that cannot be read whole is none and changes nothing.
    pub fn follow_apps(&self, announcer: &mut Announcer, changed: bool) -> Option<Forgot> {
        self.follow_list(announcer, changed, || self.installed.read())
    }

    /// `follow_apps` with `read` for the read of the installed apps (a test acts while it runs).
    pub fn follow_list(
        &self,
        announcer: &mut Announcer,
        changed: bool,
        read: impl FnOnce() -> Option<Vec<InstalledApp>>,
    ) -> Option<Forgot> {
        if !announcer.due(changed) {
            return None;
        }
        // Before the list: only what was chosen before it is judged by it.
        let kept = self.choices.kept();
        let apps = read();
        let news = announcer.heard(apps.as_deref());
        let apps = apps.filter(|_| news)?;
        Some(self.forget_apps(&kept, &apps))
    }

    /// Brings what the library keeps in line with `apps`, the whole list of the installed apps
    /// (ADR-064 point 6): `kept` is what it kept before the list was read. A store that cannot be
    /// written is logged and stays as it was until the next change or start.
    fn forget_apps(&self, kept: &Kept, apps: &[InstalledApp]) -> Forgot {
        let installed = choices::by_id(apps);
        let mut forgot = Forgot::default();
        for (profile, held) in &kept.profiles {
            let (mut home_changed, mut games_changed) = (false, false);
            let stored = self.choices.update(profile, |state| {
                let before = state.clone();
                if !state.forget(held, &installed) {
                    return Ok(false);
                }
                let view = self.view.lock().map_err(|_| Status::Failed)?;
                let served = |s: &ProfileState| {
                    let seen = view.games_of(profile, &s.games);
                    s.home.home(&games::holders(&seen, &s.games))
                };
                home_changed = served(&before) != served(state);
                games_changed = before.games != state.games;
                Ok(true)
            });
            let Ok((true, _)) = stored else { continue };
            eprintln!("ruya-library: the choices of {profile} follow the installed apps");
            forgot.items |= games_changed;
            if home_changed {
                forgot.homes.push(profile.clone());
            }
        }
        let held = &kept.console.play_with;
        if !held.is_empty() {
            let stored = self.choices.update_console(|console| {
                Ok(play_with::reconcile(
                    &mut console.play_with,
                    held,
                    &installed,
                ))
            });
            if matches!(stored, Ok((true, _))) {
                eprintln!("ruya-library: the choices for all profiles follow the installed apps");
            }
        }
        forgot
    }

    /// The icon worker's queue (RUY-458): asked now, for the first scan, and after every later one.
    pub fn with_icon_worker(mut self, worker: Sender<()>) -> Self {
        self.icon_worker = Some(worker);
        self.want_icons();
        self
    }

    /// Where the end of a `reading` at its limit is announced to (`late_reads`).
    pub fn with_late_reads(mut self, late_reads: Sender<Instant>) -> Self {
        self.late_reads = Some(late_reads);
        self
    }

    fn want_icons(&self) {
        if let Some(worker) = &self.icon_worker {
            if worker.send(()).is_err() {
                eprintln!("ruya-library: the icon worker has stopped");
            }
        }
    }

    /// The Flatpaks whose icon is to be found and whether they are all of them
    /// (`View::icons_wanted`), for the icon worker's pass.
    pub fn icons_wanted(&self) -> (Vec<App>, bool) {
        self.view
            .lock()
            .map(|view| view.icons_wanted())
            .unwrap_or_default()
    }

    /// The icons the worker found: true when the list changed; the caller then sends
    /// `ItemsChanged` with `announce`.
    pub fn set_icons(&self, icons: &Icons) -> bool {
        self.store(|view| view.set_icons(icons.clone()))
    }

    /// The ROM items of a new read of the collection (`roms.rs`): true when the list changed or a
    /// `reading` ended; the caller then sends `ItemsChanged` with `announce`. Writes the first-seen store:
    /// call it off the executor.
    pub fn set_roms(&self, items: Vec<Item>) -> bool {
        // Only a successful read comes here (`main.rs` `read_roms`): it is the whole collection.
        let mut read = Scan::whole(items);
        self.added.stamp(Scope::Rom, &mut read);
        self.store(|view| view.set_roms(read.items))
    }

    /// A read of the collection failed: true when `ItemsChanged` is due, because a `reading` ended.
    pub fn roms_failed(&self) -> bool {
        self.store(View::roms_ended)
    }

    /// Ends every `reading` that is at its limit now (`first_reads::LIMIT`); true when there was one:
    /// `ItemsChanged` is due.
    pub fn end_late_reads(&self, now: Instant) -> bool {
        self.store(|view| view.end_late_reads(now))
    }

    /// A Flatpak scan, stamped, into the view; true when the list changed. Writes the
    /// first-seen store: for a thread that may block.
    fn take_scan(&self, mut scan: Scan) -> bool {
        self.added.stamp(Scope::Flatpak, &mut scan);
        self.show_flatpak(scan)
    }

    /// A stamped Flatpak scan into the view, and a pass of the icon worker over it; true when the
    /// list changed.
    fn show_flatpak(&self, scan: Scan) -> bool {
        let changed = self.store(|view| view.set_flatpak(scan.items, scan.complete));
        self.want_icons();
        changed
    }

    /// A stamped Steam read into the view; true when the profile's list changed or its `reading` ended.
    fn show_steam(&self, profile: &str, read: Scan) -> bool {
        self.store(|view| view.put(profile, read))
    }

    /// `PutProfileItems`' rule, the caller check and the decoding aside: `profile`'s Steam items,
    /// stamped with when they first showed up, into the view; true when its list changed or its
    /// `reading` ended. Writes the first-seen store: for a thread that may block.
    pub fn put_steam(&self, profile: &str, mut read: Scan) -> bool {
        self.added.stamp(Scope::Steam(profile), &mut read);
        self.show_steam(profile, read)
    }

    /// The profiles the library keeps something of, on disk or in memory. Reads the stores: for a
    /// thread that may block.
    pub fn profiles_held(&self) -> BTreeSet<String> {
        let mut held = self.choices.profiles();
        held.extend(self.added.profiles());
        if let Ok(view) = self.view.lock() {
            held.extend(view.profiles());
        }
        held
    }

    /// Drops what the library keeps of the profiles `gone` (ADR-062): their choices, Home and views, when
    /// their Steam games first showed up, and their Steam items. True when `ItemsChanged` is due.
    /// Writes the stores: for a thread that may block.
    pub fn drop_profiles(&self, gone: &BTreeSet<String>) -> bool {
        let mut dropped = self.choices.drop_profiles(gone);
        dropped.extend(self.added.drop_profiles(gone));
        for profile in dropped {
            eprintln!("ruya-library: the library data of {profile} removed with the profile");
        }
        self.store(|view| view.drop_profiles(gone))
    }

    /// Development (`--session`): the root-only call takes any caller, since nothing on the
    /// session bus is root. Logged, so it is never off unnoticed.
    pub fn without_caller_check(mut self) -> Self {
        eprintln!("ruya-library: development mode: PutProfileItems takes any caller");
        self.check_caller = false;
        self
    }

    /// The Flatpak id of the `.play` item `id` (`choices::play_app` on the current Flatpak items).
    fn play_app(&self, id: &str) -> Result<String, Status> {
        match self.view.lock() {
            Ok(view) => choices::play_app(view.flatpak(), id),
            Err(_) => Err(Status::Failed),
        }
    }

    /// Whether the sender of `header` may make the root-only call: its uid as the bus knows it
    /// (`GetConnectionUnixUser`), by `view::may_put`. A sender the bus cannot name is refused.
    async fn caller_allowed(&self, header: &Header<'_>, connection: &Connection) -> bool {
        if !self.check_caller {
            return true;
        }
        let Some(sender) = header.sender() else {
            return false;
        };
        let uid = match zbus::fdo::DBusProxy::new(connection).await {
            Ok(bus) => {
                bus.get_connection_unix_user(BusName::Unique(sender.clone()))
                    .await
            }
            Err(err) => Err(err.into()),
        };
        match uid {
            Ok(uid) => may_put(uid),
            Err(err) => {
                eprintln!("ruya-library: the caller {sender} has no uid: {err}");
                false
            }
        }
    }

    /// `GetRunnerChoice`'s rule.
    pub fn runner_choice(&self, profile: &str, id: &str) -> Result<String, Status> {
        if !ruya_ids::valid_profile_id(profile) {
            return Err(Status::Invalid);
        }
        let app = self.play_app(id)?;
        self.choices.get(profile, &app)
    }

    /// `SetRunnerChoice`'s rule: true when the choice changed.
    pub fn store_runner_choice(
        &self,
        profile: &str,
        id: &str,
        choice: &str,
    ) -> Result<bool, Status> {
        if !ruya_ids::valid_profile_id(profile) || !choices::valid_choice(choice) {
            return Err(Status::Invalid);
        }
        let app = self.play_app(id)?;
        self.choices.set(profile, &app, choice)
    }

    /// `GetControllerChoice`'s rule: the profile's choice and what comes out of it.
    pub fn controller_choice(
        &self,
        profile: &str,
        id: &str,
    ) -> Result<(Option<Pads>, controller::Decision), Status> {
        if !ruya_ids::valid_profile_id(profile) {
            return Err(Status::Invalid);
        }
        let app = self.controller_app(id)?;
        let choice = self.choices.controller(profile, &app.id)?;
        Ok((choice, controller::decide(choice, app.package, app.kind)))
    }

    /// `SetControllerChoice`'s rule: true when the choice changed.
    pub fn store_controller_choice(
        &self,
        profile: &str,
        id: &str,
        choice: &str,
    ) -> Result<bool, Status> {
        if !ruya_ids::valid_profile_id(profile) {
            return Err(Status::Invalid);
        }
        let choice = controller::parse_choice(choice)?;
        let app = self.controller_app(id)?;
        self.choices.set_controller(profile, &app.id, choice)
    }

    fn controller_app(&self, id: &str) -> Result<controller::App, Status> {
        let view = self.view.lock().map_err(|_| Status::Failed)?;
        controller::app_of(view.flatpak(), id)
    }

    /// What `ResolveRunner` resolves: the item's deployment, the image's runners and the choice.
    fn resolution_inputs(
        &self,
        id: &str,
        choice: &str,
    ) -> Result<(PathBuf, PathBuf, Override), Status> {
        let over = ruya_play_launch::parse_choice(choice).ok_or(Status::Invalid)?;
        let app = self.play_app(id)?;
        let files = play::deployment_files(&self.sources.play_root, &app).ok_or(Status::NotPlay)?;
        Ok((files, self.sources.play_runners.clone(), over))
    }

    /// `ResolveRunner`'s rule: the launcher's own dry run with that choice (the code `ListItems`
    /// gives the package's default to). Off Linux nothing is resolved: an empty resolution.
    pub fn runner_resolution(&self, id: &str, choice: &str) -> Result<Resolution, Status> {
        let (files, runners, over) = self.resolution_inputs(id, choice)?;
        Ok(runners::resolve_in_place(&files, &runners, over).unwrap_or_default())
    }

    /// Changes `profile`'s links and preferences with `change`, given the games it sees now, and
    /// stores them. True when they changed (`ItemsChanged`). Its Home is settled first,
    /// while the links still say which game a missing installation was in.
    fn change_games(
        &self,
        profile: &str,
        change: impl FnOnce(&mut GameChoices, &[Game]) -> Result<bool, Status>,
    ) -> Result<bool, Status> {
        let mut changed = false;
        self.choices.update(profile, |state| {
            let view = self.view.lock().map_err(|_| Status::Failed)?;
            let seen = view.games_of(profile, &state.games);
            let before = state.home.clone();
            let holders = games::holders(&seen, &state.games);
            state.home.settle(&holders, |id| view.is_gone(profile, id));
            changed = change(&mut state.games, &seen)?;
            Ok(changed || state.home != before)
        })?;
        Ok(changed)
    }

    /// `LinkInstallations`' rule: the game of `b` joins the game of `a`.
    pub fn link(&self, profile: &str, a: &str, b: &str) -> Result<bool, Status> {
        self.change_games(profile, |c, seen| games::link(c, seen, a, b))
    }

    /// `UnlinkInstallation`'s rule.
    pub fn unlink(&self, profile: &str, installation: &str) -> Result<bool, Status> {
        self.change_games(profile, |c, seen| games::unlink(c, seen, installation))
    }

    /// `SetPreferredInstallation`'s rule.
    pub fn prefer(&self, profile: &str, game: &str, installation: &str) -> Result<bool, Status> {
        self.change_games(profile, |c, seen| {
            games::prefer(c, seen, game, installation)
        })
    }

    /// `GetHome`'s rule: `profile`'s Home over the games it sees now.
    pub fn home(&self, profile: &str) -> Result<Home, Status> {
        let state = self.choices.state(profile)?;
        let seen = self
            .view
            .lock()
            .map_err(|_| Status::Failed)?
            .games_of(profile, &state.games);
        Ok(state.home.home(&games::holders(&seen, &state.games)))
    }

    /// The rule of every Home setter: `profile`'s layout is settled (`HomeLayout::settle`), changed
    /// with `change` and stored. True when what `GetHome` answers changed (`HomeChanged`).
    pub fn change_home(
        &self,
        profile: &str,
        change: impl FnOnce(&mut HomeLayout, &Holders) -> Result<(), Status>,
    ) -> Result<bool, Status> {
        let mut served = false;
        self.choices.update(profile, |state| {
            let view = self.view.lock().map_err(|_| Status::Failed)?;
            let seen = view.games_of(profile, &state.games);
            let holders = games::holders(&seen, &state.games);
            let (before, shown) = (state.home.clone(), state.home.home(&holders));
            state.home.settle(&holders, |id| view.is_gone(profile, id));
            change(&mut state.home, &holders)?;
            served = state.home.home(&holders) != shown;
            Ok(state.home != before)
        })?;
        Ok(served)
    }

    /// `GetViews`' rule: `profile`'s views of the library's pages.
    pub fn views(&self, profile: &str) -> Result<Views, Status> {
        Ok(self.choices.state(profile)?.views)
    }

    /// `SetView`'s rule. True when what `GetViews` answers changed (`ViewsChanged`).
    pub fn set_page_view(&self, profile: &str, page: &str, view: &Dict) -> Result<bool, Status> {
        let view = view_from(view)?;
        let stored = self.choices.update(profile, |s| s.views.set(page, view));
        stored.map(|(changed, _)| changed)
    }

    /// Whether `systems.toml` names `system`.
    fn knows_system(&self, system: &str) -> bool {
        self.sources
            .systems
            .as_ref()
            .is_some_and(|s| s.contains(system))
    }

    /// `MatchRom`: the entries of the collection a package of `system` with the dumps `sha1s` can use,
    /// as an installed port's are found; `failed` until the collection was read once in this run.
    pub fn rom_match(&self, system: &str, sha1s: &[String]) -> Result<Vec<String>, Status> {
        let need = romlink::requirement(system, sha1s).ok_or(Status::Invalid)?;
        let view = self.view.lock().map_err(|_| Status::Failed)?;
        view.rom_matches(&need).ok_or(Status::Failed)
    }

    /// The system of ROM item `item` and its Play-with candidates, from the current view: `invalid`
    /// for an id that is not `rom:<entry-id>`, `unknown` for one the collection does not hold.
    fn rom_candidates(&self, item: &str) -> Result<(String, Vec<Candidate>), Status> {
        if !matches!(ruya_ids::parse_item(item), Some(ruya_ids::ItemId::Rom(_))) {
            return Err(Status::Invalid);
        }
        let view = self.view.lock().map_err(|_| Status::Failed)?;
        let rom = view
            .rom(item)
            .and_then(|i| i.rom.as_ref())
            .ok_or(Status::Unknown)?;
        let candidates = play_with::candidates(view.flatpak(), &rom.system, &rom.ports);
        Ok((rom.system.clone(), candidates))
    }

    /// What a Play with read asks about (`item` of PlayWith and PlayWithCandidates): `system:<id>`
    /// (the key grammar of SetPlayWith, read by `play_with::parse_key`; `invalid` for a system
    /// `systems.toml` does not name) or else a ROM item (`rom_candidates`'s statuses).
    fn subject(&self, item: &str) -> Result<Subject, Status> {
        if let Some(Key::System(system)) = play_with::parse_key(item) {
            if !self.knows_system(system) {
                return Err(Status::Invalid);
            }
            let view = self.view.lock().map_err(|_| Status::Failed)?;
            return Ok(Subject {
                item: None,
                system: system.to_owned(),
                candidates: play_with::candidates(view.flatpak(), system, &[]),
            });
        }
        let (system, candidates) = self.rom_candidates(item)?;
        Ok(Subject {
            item: Some(item.to_owned()),
            system,
            candidates,
        })
    }

    /// What a Play with read of `profile` about `item` asks (two small file reads).
    fn question(&self, profile: &str, item: &str) -> Result<Question, Status> {
        if !ruya_ids::valid_profile_id(profile) {
            return Err(Status::Invalid);
        }
        Ok(Question {
            subject: self.subject(item)?,
            mine: self.choices.state(profile)?.play_with,
            all: self.choices.console()?.play_with,
        })
    }

    /// The deployed builds of the apps `question` names, read off the executor.
    async fn builds_for(&self, question: &Question) -> Builds {
        let apps = question.apps();
        if apps.is_empty() {
            return Builds::new();
        }
        let installed = self.installed.clone();
        blocking::unblock(move || installed.builds(&apps)).await
    }

    /// `PlayWith`'s rule: the app Play of ROM item `item` uses for `profile`, and where the choice
    /// comes from; `no_app` when nothing resolves.
    pub async fn play_with_app(
        &self,
        profile: &str,
        item: &str,
    ) -> Result<(String, Origin), Status> {
        let question = self.question(profile, item)?;
        question.app(&self.builds_for(&question).await)
    }

    /// `PlayWithCandidates`' rule: the apps that play ROM item `item` (or system `system:<id>`), the
    /// one Play uses for `profile` and the system's default marked with where it comes from.
    pub async fn play_with_choices(
        &self,
        profile: &str,
        item: &str,
    ) -> Result<Vec<CandidateChoice>, Status> {
        let question = self.question(profile, item)?;
        Ok(question.candidates(&self.builds_for(&question).await))
    }

    /// `SetPlayWith`'s checks before anything is stored: a profile id, a key in the grammar whose
    /// system `systems.toml` knows (or, to set one, whose ROM item the collection holds) and, unless
    /// `app` is "" (a clear), an app that is a current candidate for that system or ROM.
    pub fn check_play_with(&self, profile: &str, key: &str, app: &str) -> Result<(), Status> {
        if !ruya_ids::valid_profile_id(profile) {
            return Err(Status::Invalid);
        }
        let candidates = match play_with::parse_key(key).ok_or(Status::Invalid)? {
            // A clear needs no item: a choice for a game that left the collection can still go.
            Key::Item(_) if app.is_empty() => return Ok(()),
            Key::Item(item) => self.rom_candidates(item)?.1,
            Key::System(_) => self.subject(key)?.candidates,
        };
        if app.is_empty() {
            return Ok(());
        }
        if !ruya_flatpak::valid_app_id(app) {
            return Err(Status::Invalid);
        }
        if candidates.iter().any(|c| c.app == app) {
            Ok(())
        } else {
            Err(Status::Invalid)
        }
    }

    /// `SetPlayWith`'s rule (`temporary_guest`: Profiles1 lists `profile` among its temporary
    /// guests; the D-Bus adapter asks only for `all_profiles`): sets or clears (`app` "") `key` in
    /// the all-profiles layer or in `profile`'s. The choice is for the build of `app` that is deployed
    /// now: `failed` when that cannot be told. True when the layer changed.
    pub fn store_play_with(
        &self,
        profile: &str,
        key: &str,
        app: &str,
        all_profiles: bool,
        temporary_guest: bool,
    ) -> Result<bool, Status> {
        self.check_play_with(profile, key, app)?;
        // Owner (RUY-838): every profile may set the all-profiles layer but a temporary guest.
        if all_profiles && temporary_guest {
            return Err(Status::NotAllowed);
        }
        let choice = if app.is_empty() {
            None
        } else {
            let build = self.installed.builds(&BTreeSet::from([app.to_owned()]));
            let build = build.into_values().next().ok_or_else(|| {
                eprintln!("ruya-library: SetPlayWith {key:?}: the build of {app} cannot be told");
                Status::Failed
            })?;
            Some(Choice {
                app: app.to_owned(),
                build,
            })
        };
        let set = |layer: &mut Layer| {
            play_with::store(layer, key, choice).map_err(|play_with::Full| {
                eprintln!(
                    "ruya-library: SetPlayWith {key:?}: already {} choices, not stored",
                    play_with::MAX_KEYS
                );
                Status::Failed
            })
        };
        if all_profiles {
            return self
                .choices
                .update_console(|s| set(&mut s.play_with))
                .map(|(changed, _)| changed);
        }
        self.choices
            .update(profile, |s| set(&mut s.play_with))
            .map(|(changed, _)| changed)
    }

    /// `SetPlayWith` after Profiles1's answer: `guests` is ListGuests' ids (or why it failed),
    /// asked by the D-Bus adapter for `all_profiles` only (`Ok` of none otherwise). The guest rule
    /// (`play_with::guest_rule`) fails closed: no answer stores nothing and is `failed`.
    pub fn store_play_with_guests(
        &self,
        profile: &str,
        key: &str,
        app: &str,
        all_profiles: bool,
        guests: Result<Vec<String>, String>,
    ) -> Result<bool, Status> {
        let temporary_guest = play_with::guest_rule(guests, profile)?;
        self.store_play_with(profile, key, app, all_profiles, temporary_guest)
    }

    /// `AppNames`: the title of each of `apps` that is in the library.
    fn names_of(&self, apps: &[String]) -> Result<HashMap<String, String>, Status> {
        if apps.len() > MAX_NAMES || !apps.iter().all(|id| ruya_flatpak::valid_app_id(id)) {
            return Err(Status::Invalid);
        }
        let asked: BTreeSet<&str> = apps.iter().map(String::as_str).collect();
        let view = self.view.lock().map_err(|_| Status::Failed)?;
        let named = view.flatpak().iter().filter_map(|item| {
            let id = item.id.strip_prefix(ruya_ids::FLATPAK_ITEM)?;
            asked
                .contains(id)
                .then(|| (id.to_owned(), item.title.clone()))
        });
        Ok(named.collect())
    }

    /// `ListItems`' rule: the games `profile` ("" is nobody) sees, `reading` while they may be
    /// incomplete because a first read has not ended; `invalid` with none for a malformed id.
    pub fn list(&self, profile: &str, now: Instant) -> (Status, Vec<Dict>) {
        let choices = if profile.is_empty() {
            GameChoices::default()
        } else if ruya_ids::valid_profile_id(profile) {
            // A file that cannot be read leaves the profile with its plain games (logged there).
            let state = self.choices.state(profile);
            state.map(|s| s.games).unwrap_or_default()
        } else {
            return (Status::Invalid, Vec::new());
        };
        let Ok(mut view) = self.view.lock() else {
            return (Status::Failed, Vec::new());
        };
        let asked = view.ask(profile, now);
        let games = view.games_of(profile, &choices);
        drop(view);
        let status = match asked {
            Asked::Ended => Status::Ok,
            Asked::Reading(due) => {
                if let (Some(due), Some(late_reads)) = (due, &self.late_reads) {
                    if late_reads.send(due).is_err() {
                        eprintln!("ruya-library: the end of late reads has stopped");
                    }
                }
                Status::Reading
            }
        };
        (status, games.iter().map(record).collect())
    }

    /// The answer of an installation call: its status, after `ItemsChanged` when the list changed.
    async fn answer(
        result: Result<bool, Status>,
        call: &str,
        emitter: &SignalEmitter<'_>,
    ) -> String {
        match result {
            Ok(changed) => {
                if changed {
                    Self::announce(emitter).await;
                }
                Status::Ok.as_str().to_owned()
            }
            Err(status) => {
                eprintln!("ruya-library: {call} answered {}", status.as_str());
                status.as_str().to_owned()
            }
        }
    }

    /// The answer of a Home setter: its status, after `HomeChanged` when `profile`'s Home changed.
    async fn answer_home(
        result: Result<bool, Status>,
        call: &str,
        profile: &str,
        emitter: &SignalEmitter<'_>,
    ) -> String {
        if result == Ok(true) {
            Self::announce_homes(&[profile.to_owned()], emitter).await;
        }
        Self::status_for(result, call, profile)
    }

    /// The status a setter of `profile`'s choices answers; a refusal is logged.
    fn status_for(result: Result<bool, Status>, call: &str, profile: &str) -> String {
        let status = result.err().unwrap_or(Status::Ok).as_str();
        if result.is_err() {
            eprintln!("ruya-library: {call} for {profile:?} answered {status}");
        }
        status.to_owned()
    }

    /// Changes the view with `change`; true when `ItemsChanged` is due.
    fn store(&self, change: impl FnOnce(&mut View) -> bool) -> bool {
        match self.view.lock() {
            Ok(mut view) => change(&mut view),
            Err(_) => false,
        }
    }

    /// Scans on the calling thread (the watcher thread in `main.rs`, never the executor).
    /// True when the list changed; the caller then sends `ItemsChanged` with `announce`.
    pub fn refresh(&self) -> bool {
        self.take_scan(scan(&self.sources))
    }

    /// Sends `HomeChanged` for each of `profiles`.
    pub async fn announce_homes(profiles: &[String], emitter: &SignalEmitter<'_>) {
        for profile in profiles {
            if let Err(err) = Self::home_changed(emitter, profile).await {
                eprintln!("ruya-library: emitting HomeChanged failed: {err}");
            }
        }
    }

    /// Sends `InstalledAppsChanged`.
    pub async fn announce_installed(emitter: &SignalEmitter<'_>) {
        if let Err(err) = Self::installed_apps_changed(emitter).await {
            eprintln!("ruya-library: emitting InstalledAppsChanged failed: {err}");
        }
    }

    /// Sends `ItemsChanged`.
    pub async fn announce(emitter: &SignalEmitter<'_>) {
        if let Err(err) = Self::items_changed(emitter).await {
            eprintln!("ruya-library: emitting ItemsChanged failed: {err}");
        }
    }
}

/// GameData1, the ROM collection (internal, ADR-048): ruya-library calls its `ListEntries` only
/// (its `method_callers` entry in image/security-baseline.json).
pub const GAMEDATA_NAME: &str = "org.ruyaos.GameData1";
pub const GAMEDATA_PATH: &str = "/org/ruyaos/GameData1";

/// The interface `connection` serves; `None` when it is gone (logged).
pub async fn library(connection: &Connection) -> Option<InterfaceRef<LibraryIface>> {
    let server = connection.object_server();
    let iface = server.interface::<_, LibraryIface>(OBJECT_PATH).await;
    iface
        .map_err(|err| eprintln!("ruya-library: interface not found: {err}"))
        .ok()
}

/// How often Profiles1 is asked again while it does not answer.
const PROFILES_RETRY: Duration = Duration::from_secs(5);

/// Follows who exists for as long as the bus is up (ADR-062): every whole answer of Profiles1 (at
/// start, on `ProfilesChanged`, when its name comes back) drops what the library held, before it
/// asked, of a profile or a guest that is gone. No answer, an error or half an answer drops
/// nothing: it does not come here. The store is read and written on the calling thread: call it
/// from one of its own.
pub async fn follow_profiles(connection: &Connection) {
    let held = || async {
        match library(connection).await {
            Some(iface) => iface.get().await.profiles_held(),
            None => BTreeSet::new(),
        }
    };
    let drop_gone = |held: BTreeSet<String>, dir: Directory| async move {
        let gone = &held - &dir.ids;
        if gone.is_empty() {
            return;
        }
        if let Some(iface) = library(connection).await {
            if iface.get().await.drop_profiles(&gone) {
                LibraryIface::announce(iface.signal_emitter()).await;
            }
        }
    };
    let who = "ruya-library";
    ruya_profiles_follow::follow_directory(connection, who, PROFILES_RETRY, true, held, drop_gone)
        .await;
}

/// One `GameData1.ListEntries` page of the whole collection (an empty filter): its records, or why
/// not (a bus error, a status that is not "ok"). A plain method call, no proxy: a proxy's property
/// cache could ask `GetAll`, which the allow-list does not hold.
pub async fn gamedata_page(
    connection: &Connection,
    offset: u32,
    limit: u32,
) -> Result<Vec<Dict>, String> {
    let filter: HashMap<&str, Variant<'_>> = HashMap::new();
    let reply = connection
        .call_method(
            Some(GAMEDATA_NAME),
            GAMEDATA_PATH,
            Some(GAMEDATA_NAME),
            "ListEntries",
            &(filter, offset, limit),
        )
        .await
        .map_err(|err| err.to_string())?;
    let (status, entries): (String, Vec<Dict>) =
        reply.body().deserialize().map_err(|err| err.to_string())?;
    if status == "ok" {
        Ok(entries)
    } else {
        Err(format!("ListEntries answered {status}"))
    }
}

/// The `a{sv}` record `ListItems` serves for one game (public for the contract test): the record of
/// its preferred installation under the game's id and latest play, with its installations.
pub fn record(game: &Game) -> Dict {
    let installations: Vec<Dict> = game
        .installations
        .iter()
        .enumerate()
        .map(|(n, i)| installation_record(i, n == game.preferred))
        .collect();
    let mut entries = item_entries(game.preferred(), &game.id, game.last_played(), game.added());
    entries.push(("installations", Variant::from(installations)));
    entries.push(("confidence", Variant::from(game.confidence.as_str())));
    if !game.suggestions.is_empty() {
        entries.push(("suggestions", Variant::from(game.suggestions.clone())));
    }
    dict(entries)
}

/// The `a{sv}` record of one installation of a game (public for the contract test).
pub fn installation_record(item: &Item, preferred: bool) -> Dict {
    let mut entries = vec![
        ("id", Variant::from(item.id.clone())),
        ("source", Variant::from(item.source.as_str())),
        ("launch", Variant::from(item.launch.clone())),
        ("available", Variant::from(games::available(item))),
        ("preferred", Variant::from(preferred)),
    ];
    if let Some(play) = &item.play {
        entries.push(("play", Variant::from(true)));
        if let Some(runner) = &play.resolution.runner {
            entries.push(("runner", Variant::from(runner.clone())));
        }
        if let Some(version) = &play.version {
            entries.push(("version", Variant::from(version.clone())));
        }
    }
    if let Some(location) = item.rom.as_ref().and_then(|rom| rom.location.as_ref()) {
        entries.push(("location", Variant::from(location.clone())));
    }
    dict(entries)
}

/// The keys of an installation's own record, under the game's `id`, `last_played` and `added`.
fn item_entries(
    item: &Item,
    id: &str,
    last_played: i64,
    added: i64,
) -> Vec<(&'static str, Variant<'static>)> {
    let art: HashMap<String, String> = item.art.iter().cloned().collect();
    let mut entries = vec![
        ("id", Variant::from(id.to_owned())),
        ("kind", Variant::from(item.kind.as_str())),
        ("title", Variant::from(item.title.clone())),
        ("source", Variant::from(item.source.as_str())),
        ("launch", Variant::from(item.launch.clone())),
        ("art", Variant::from(art)),
        ("last_played", Variant::from(last_played)),
        ("added", Variant::from(added)),
    ];
    if let Some(app) = controller::choice_app(item) {
        entries.push(("controller_choice", Variant::from(true)));
        if app.kind.is_windows() {
            entries.push(("windows", Variant::from(true)));
        }
        if app.runs_games {
            entries.push(("runs_games", Variant::from(true)));
        }
    }
    // A `.play` app adds its own keys; others have none of them (Library1 XML).
    if let Some(play) = &item.play {
        entries.push(("play", Variant::from(true)));
        entries.push(("genres", Variant::from(play.genres.clone())));
        if let Some((min, max)) = play.players {
            entries.push(("players", Variant::from((min, max))));
        }
        if let Some(controller) = &play.controller {
            entries.push(("controller", Variant::from(controller.clone())));
        }
        if !play.age_rating.is_empty() {
            let rating: HashMap<String, String> = play.age_rating.iter().cloned().collect();
            entries.push(("age_rating", Variant::from(rating)));
        }
        if let Some(tier) = &play.tier {
            entries.push(("play_tier", Variant::from(tier.clone())));
        }
        if let Some(signer) = &play.signer {
            entries.push(("play_signer", Variant::from(signer.clone())));
        }
        if let Some(key_id) = &play.signer_key_id {
            entries.push(("play_signer_key_id", Variant::from(key_id.clone())));
        }
        if !play.screenshots.is_empty() {
            entries.push(("play_screenshots", Variant::from(play.screenshots.clone())));
        }
        entries.extend(resolution_entries(&play.resolution));
        // A port that needs the player's ROM (RUY-1985); none of these keys without requires.rom.
        if let Some(rom) = &play.requires_rom {
            entries.push(("play_rom_system", Variant::from(rom.need.system.clone())));
            entries.push((
                "play_rom_system_name",
                Variant::from(rom.system_name.clone()),
            ));
            entries.push(("play_rom_name", Variant::from(rom.name.clone())));
            if let Some(size) = rom.need.size() {
                entries.push(("play_rom_size", Variant::from(size)));
            }
            if let Some(matches) = &rom.matches {
                entries.push(("play_rom_matches", Variant::from(matches.clone())));
                let labels: HashMap<String, String> =
                    rom.match_labels.clone().into_iter().collect();
                entries.push(("play_rom_match_labels", Variant::from(labels)));
            }
        }
    }
    // A ROM adds its own keys (RUY-144); others have none of them.
    if let Some(rom) = &item.rom {
        entries.push(("rom_system", Variant::from(rom.system.clone())));
        entries.push(("rom_system_name", Variant::from(rom.system_name.clone())));
        if let Some(region) = &rom.region {
            entries.push(("rom_region", Variant::from(region.clone())));
        }
        entries.push(("rom_members", Variant::from(rom.members)));
        entries.push(("rom_discs", Variant::from(rom.discs)));
        entries.push(("rom_size", Variant::from(rom.size)));
        entries.push(("rom_ports", Variant::from(rom.ports.clone())));
    }
    entries
}

fn dict(entries: Vec<(&str, Variant<'static>)>) -> Dict {
    entries
        .into_iter()
        .filter_map(|(k, v)| OwnedVariant::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

/// The runner keys of a resolution: the item record's and `ResolveRunner`'s, one code path.
/// `play_fallback` is there only when true, and only with a runner (Library1 XML).
fn resolution_entries(r: &Resolution) -> Vec<(&'static str, Variant<'static>)> {
    let mut entries: Vec<(&'static str, Variant<'static>)> = [
        ("play_runner", &r.runner),
        ("play_runner_source", &r.runner_source),
        ("play_runner_tested", &r.runner_tested),
        ("play_resolve_error", &r.resolve_error),
        ("play_resolve_code", &r.resolve_code),
    ]
    .into_iter()
    .filter_map(|(key, value)| value.as_ref().map(|v| (key, Variant::from(v.clone()))))
    .collect();
    if r.fallback && r.runner.is_some() {
        entries.push(("play_fallback", Variant::from(true)));
    }
    entries
}

/// The `a{sv}` record `ResolveRunner` serves (public for the contract test).
pub fn resolution_record(r: &Resolution) -> Dict {
    dict(resolution_entries(r))
}

/// The `a{sv}` record `PlayWithCandidates` serves for one candidate (public for the contract test).
pub fn candidate_record(c: &CandidateChoice) -> Dict {
    let mut entries = vec![
        ("app", Variant::from(c.candidate.app.clone())),
        ("name", Variant::from(c.candidate.name.clone())),
        ("kind", Variant::from(c.candidate.kind.as_str())),
        ("chosen", Variant::from(c.chosen)),
        ("default", Variant::from(c.default.is_some())),
    ];
    // Only the default's record says where the default comes from (ADR-048 A17.2).
    if let Some(origin) = c.default {
        entries.push(("origin", Variant::from(origin.as_str())));
    }
    dict(entries)
}

/// The `a{sv}` record `GetHome` serves (public for the contract test).
pub fn home_record(home: &Home) -> Dict {
    let rows: Vec<(String, bool)> = home.rows.iter().map(|r| (r.id.clone(), r.hidden)).collect();
    dict(vec![
        ("rows", Variant::from(rows)),
        ("pinned", Variant::from(home.pinned.clone())),
        ("hidden", Variant::from(home.hidden.clone())),
    ])
}

/// The `a{sv}` record `GetViews` serves for one page (public for the contract test).
pub fn view_record(view: &LibraryView) -> Dict {
    dict(vec![
        ("source", Variant::from(view.source.clone())),
        ("system", Variant::from(view.system.clone())),
        ("query", Variant::from(view.query.clone())),
        ("sort", Variant::from(view.sort.clone())),
        ("size", Variant::from(view.size.clone())),
    ])
}

/// The view that the View record `record` of a caller says; a key it has not has its default.
fn view_from(record: &Dict) -> Result<LibraryView, Status> {
    fn read<T: TryFrom<OwnedVariant>>(value: &OwnedVariant) -> Result<T, Status> {
        let value = value.try_clone().map_err(|_| Status::Failed)?;
        T::try_from(value).map_err(|_| Status::Invalid)
    }
    let mut view = LibraryView::default();
    for (key, value) in record {
        match key.as_str() {
            "source" => view.source = read(value)?,
            "system" => view.system = read(value)?,
            "query" => view.query = read(value)?,
            "sort" => view.sort = read(value)?,
            "size" => view.size = read(value)?,
            _ => return Err(Status::Invalid),
        }
    }
    Ok(view)
}

/// The `a{sv}` record `ListRunners` serves for one runner (public for the contract test).
pub fn runner_record(r: &Runner) -> Dict {
    let mut entries = vec![
        ("family", Variant::from(r.family.clone())),
        ("kind", Variant::from(r.kind.clone())),
        ("version", Variant::from(r.version.clone())),
    ];
    if let Some(licence) = &r.licence {
        entries.push(("licence", Variant::from(licence.clone())));
    }
    if let Some(url) = &r.source_url {
        entries.push(("source_url", Variant::from(url.clone())));
    }
    dict(entries)
}

#[interface(name = "org.ruyaos.Library1")]
impl LibraryIface {
    fn list_items(&self, profile: &str) -> (String, Vec<Dict>) {
        let (status, items) = self.list(profile, Instant::now());
        (status.as_str().to_owned(), items)
    }

    async fn rescan(&self, profile: &str, #[zbus(signal_emitter)] emitter: SignalEmitter<'_>) {
        let sources = self.sources.clone();
        let added = self.added.clone();
        // File and process I/O, the store's write too: not on the executor.
        let fresh = blocking::unblock(move || {
            let mut fresh = scan(&sources);
            added.stamp(Scope::Flatpak, &mut fresh);
            fresh
        })
        .await;
        if self.show_flatpak(fresh) {
            Self::announce(&emitter).await;
        }
        self.want_roms();
        // The Steam items are read as the profile (ADR-045): ruya-session runs the reader.
        if ruya_ids::valid_profile_id(profile) {
            if let Err(err) = Self::profile_scan_wanted(&emitter, profile).await {
                eprintln!("ruya-library: emitting ProfileScanWanted failed: {err}");
            }
        }
    }

    #[zbus(signal)]
    async fn items_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    async fn installed_apps(&self) -> (String, Vec<InstalledRow>) {
        let installed = self.installed.clone();
        // File I/O: not on the executor.
        match blocking::unblock(move || installed.read()).await {
            Some(apps) => {
                let rows = apps.into_iter().map(installed_row).collect();
                (Status::Ok.as_str().to_owned(), rows)
            }
            None => (Status::Failed.as_str().to_owned(), Vec::new()),
        }
    }

    fn app_names(&self, apps: Vec<String>) -> (String, HashMap<String, String>) {
        let (status, names) = match self.names_of(&apps) {
            Ok(names) => (Status::Ok, names),
            Err(status) => (status, HashMap::new()),
        };
        (status.as_str().to_owned(), names)
    }

    #[zbus(signal)]
    async fn installed_apps_changed(emitter: &SignalEmitter<'_>) -> zbus::Result<()>;

    async fn put_profile_items(
        &self,
        profile: &str,
        data: String,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] connection: &Connection,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        if !self.caller_allowed(&header, connection).await {
            eprintln!("ruya-library: PutProfileItems from a caller that is not root, refused");
            return Status::NotAllowed.as_str().to_owned();
        }
        if !ruya_ids::valid_profile_id(profile) {
            return Status::Invalid.as_str().to_owned();
        }
        if data.is_empty() {
            eprintln!("ruya-library: the Steam reader of {profile} failed, its list stays");
            if self.store(|view| view.steam_ended(profile)) {
                Self::announce(&emitter).await;
            }
            return Status::Ok.as_str().to_owned();
        }
        // Up to 32 MiB of JSON and the store's write: not on the executor.
        let added = self.added.clone();
        let who = profile.to_owned();
        let read = blocking::unblock(move || {
            profile_items::decode(&data).map(|mut read| {
                added.stamp(Scope::Steam(&who), &mut read);
                read
            })
        })
        .await;
        let read = match read {
            Ok(read) => read,
            Err(why) => {
                eprintln!(
                    "ruya-library: the Steam items of {profile} refused: {}",
                    why.as_str()
                );
                if self.store(|view| view.steam_ended(profile)) {
                    Self::announce(&emitter).await;
                }
                return Status::Invalid.as_str().to_owned();
            }
        };
        let count = read.items.len();
        if self.show_steam(profile, read) {
            Self::announce(&emitter).await;
        }
        eprintln!("ruya-library: {count} Steam items for {profile}");
        Status::Ok.as_str().to_owned()
    }

    #[zbus(signal)]
    async fn profile_scan_wanted(emitter: &SignalEmitter<'_>, profile: &str) -> zbus::Result<()>;

    async fn list_runners(&self) -> Vec<Dict> {
        let dir = self.sources.play_runners.clone();
        // File I/O: not on the executor.
        let found = blocking::unblock(move || runners::list_in_place(&dir)).await;
        found.iter().map(runner_record).collect()
    }

    fn get_runner_choice(&self, profile: &str, id: &str) -> (String, String) {
        match self.runner_choice(profile, id) {
            Ok(choice) => (Status::Ok.as_str().to_owned(), choice),
            Err(status) => (status.as_str().to_owned(), String::new()),
        }
    }

    async fn set_runner_choice(
        &self,
        profile: &str,
        id: &str,
        choice: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        match self.store_runner_choice(profile, id, choice) {
            Ok(changed) => {
                if changed {
                    if let Err(err) =
                        Self::runner_choice_changed(&emitter, profile, id, choice).await
                    {
                        eprintln!("ruya-library: emitting RunnerChoiceChanged failed: {err}");
                    }
                }
                Status::Ok.as_str().to_owned()
            }
            Err(status) => {
                eprintln!(
                    "ruya-library: SetRunnerChoice {choice:?} for {id:?} of {profile:?} answered {}",
                    status.as_str()
                );
                status.as_str().to_owned()
            }
        }
    }

    fn get_controller_choice(&self, profile: &str, id: &str) -> (String, String, String, String) {
        let texts = |status: Status, choice: &str, pads: &str, why: &str| {
            let status = status.as_str().to_owned();
            (status, choice.to_owned(), pads.to_owned(), why.to_owned())
        };
        match self.controller_choice(profile, id) {
            Ok((choice, decision)) => texts(
                Status::Ok,
                controller::choice_word(choice),
                decision.pads.as_str(),
                decision.why.as_str(),
            ),
            Err(status) => texts(status, "", "", ""),
        }
    }

    async fn set_controller_choice(
        &self,
        profile: &str,
        id: &str,
        choice: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let result = self.store_controller_choice(profile, id, choice);
        if result == Ok(true) {
            if let Err(err) = Self::controller_choice_changed(&emitter, profile, id, choice).await {
                eprintln!("ruya-library: emitting ControllerChoiceChanged failed: {err}");
            }
        }
        Self::status_for(result, "SetControllerChoice", profile)
    }

    async fn resolve_runner(&self, id: &str, choice: &str) -> (String, Dict) {
        let (files, runners, over) = match self.resolution_inputs(id, choice) {
            Ok(inputs) => inputs,
            Err(status) => return (status.as_str().to_owned(), Dict::new()),
        };
        // The dry run reads the package and the runners folder: not on the executor.
        let r = blocking::unblock(move || {
            runners::resolve_in_place(&files, &runners, over).unwrap_or_default()
        })
        .await;
        (Status::Ok.as_str().to_owned(), resolution_record(&r))
    }

    async fn set_preferred_installation(
        &self,
        profile: &str,
        game: &str,
        installation: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let result = self.prefer(profile, game, installation);
        Self::answer(result, "SetPreferredInstallation", &emitter).await
    }

    async fn link_installations(
        &self,
        profile: &str,
        a: &str,
        b: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let result = self.link(profile, a, b);
        Self::answer(result, "LinkInstallations", &emitter).await
    }

    async fn unlink_installation(
        &self,
        profile: &str,
        installation: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let result = self.unlink(profile, installation);
        Self::answer(result, "UnlinkInstallation", &emitter).await
    }

    async fn play_with(&self, profile: &str, item: &str) -> (String, String, String) {
        match self.play_with_app(profile, item).await {
            Ok((app, origin)) => (
                Status::Ok.as_str().to_owned(),
                app,
                origin.as_str().to_owned(),
            ),
            Err(status) => (status.as_str().to_owned(), String::new(), String::new()),
        }
    }

    async fn play_with_candidates(&self, profile: &str, item: &str) -> (String, Vec<Dict>) {
        match self.play_with_choices(profile, item).await {
            Ok(list) => (
                Status::Ok.as_str().to_owned(),
                list.iter().map(candidate_record).collect(),
            ),
            Err(status) => (status.as_str().to_owned(), Vec::new()),
        }
    }

    fn match_rom(&self, system: &str, sha1s: Vec<String>) -> (String, Vec<String>) {
        match self.rom_match(system, &sha1s) {
            Ok(entries) => (Status::Ok.as_str().to_owned(), entries),
            Err(status) => (status.as_str().to_owned(), Vec::new()),
        }
    }

    async fn set_play_with(
        &self,
        profile: &str,
        key: &str,
        app: &str,
        all_profiles: bool,
        #[zbus(connection)] connection: &Connection,
    ) -> String {
        // Profiles1 is asked only for the all-profiles layer, and only for a request that is
        // otherwise good: one ListGuests.
        let guests = if all_profiles {
            if let Err(status) = self.check_play_with(profile, key, app) {
                return status.as_str().to_owned();
            }
            ruya_profiles_client::temporary_guests(connection)
                .await
                .map_err(|err| err.to_string())
        } else {
            Ok(Vec::new())
        };
        match self.store_play_with_guests(profile, key, app, all_profiles, guests) {
            Ok(_) => Status::Ok.as_str().to_owned(),
            Err(status) => {
                eprintln!(
                    "ruya-library: SetPlayWith {key:?} {app:?} for {profile:?} (all profiles {all_profiles}) answered {}",
                    status.as_str()
                );
                status.as_str().to_owned()
            }
        }
    }

    fn get_home(&self, profile: &str) -> (String, Dict) {
        match self.home(profile) {
            Ok(home) => (Status::Ok.as_str().to_owned(), home_record(&home)),
            Err(status) => (status.as_str().to_owned(), Dict::new()),
        }
    }

    async fn set_home_row_hidden(
        &self,
        profile: &str,
        row: &str,
        hidden: bool,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let result = self.change_home(profile, |home, _| home.set_row_hidden(row, hidden));
        Self::answer_home(result, "SetHomeRowHidden", profile, &emitter).await
    }

    async fn move_home_row(
        &self,
        profile: &str,
        row: &str,
        index: u32,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let result = self.change_home(profile, |home, _| home.move_row(row, index as usize));
        Self::answer_home(result, "MoveHomeRow", profile, &emitter).await
    }

    async fn pin_item(
        &self,
        profile: &str,
        item: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let result = self.change_home(profile, |home, seen| home.pin(item, seen));
        Self::answer_home(result, "PinItem", profile, &emitter).await
    }

    async fn unpin_item(
        &self,
        profile: &str,
        item: &str,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let result = self.change_home(profile, |home, seen| home.unpin(item, seen));
        Self::answer_home(result, "UnpinItem", profile, &emitter).await
    }

    async fn move_pin(
        &self,
        profile: &str,
        item: &str,
        index: u32,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let result = self.change_home(profile, |home, seen| {
            home.move_pin(item, index as usize, seen)
        });
        Self::answer_home(result, "MovePin", profile, &emitter).await
    }

    async fn set_item_hidden(
        &self,
        profile: &str,
        item: &str,
        hidden: bool,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let result = self.change_home(profile, |home, seen| {
            home.set_item_hidden(item, hidden, seen)
        });
        Self::answer_home(result, "SetItemHidden", profile, &emitter).await
    }

    #[zbus(signal)]
    async fn home_changed(emitter: &SignalEmitter<'_>, profile: &str) -> zbus::Result<()>;

    fn get_views(&self, profile: &str) -> (String, HashMap<String, Dict>) {
        match self.views(profile) {
            Ok(views) => {
                let views = views.iter().map(|(p, v)| (p.clone(), view_record(v)));
                (Status::Ok.as_str().to_owned(), views.collect())
            }
            Err(status) => (status.as_str().to_owned(), HashMap::new()),
        }
    }

    async fn set_view(
        &self,
        profile: &str,
        page: &str,
        view: Dict,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> String {
        let result = self.set_page_view(profile, page, &view);
        if result == Ok(true) {
            if let Err(err) = Self::views_changed(&emitter, profile).await {
                eprintln!("ruya-library: emitting ViewsChanged failed: {err}");
            }
        }
        Self::status_for(result, "SetView", profile)
    }

    #[zbus(signal)]
    async fn views_changed(emitter: &SignalEmitter<'_>, profile: &str) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn runner_choice_changed(
        emitter: &SignalEmitter<'_>,
        profile: &str,
        id: &str,
        choice: &str,
    ) -> zbus::Result<()>;

    #[zbus(signal)]
    async fn controller_choice_changed(
        emitter: &SignalEmitter<'_>,
        profile: &str,
        id: &str,
        choice: &str,
    ) -> zbus::Result<()>;
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::{Kind, Source};
    use crate::play::PlayInfo;
    use crate::romlink::tests::{entry, labelled, port, A, B};
    use ruya_contract_test::installation::{commit, Console};

    /// A library with these Flatpak items and ROM entries, as a scan and a read of the collection
    /// bring them (off Linux a scan reads no `play.json`, so the ports are given); the Flatpaks are
    /// deployed on `console`.
    fn library(
        console: &Console,
        state: &Path,
        flatpak: Vec<Item>,
        roms: Vec<Item>,
    ) -> LibraryIface {
        struct Nothing;
        impl crate::flatpak::AppLister for Nothing {
            fn list(&self, _: ruya_flatpak::Installation) -> Result<Option<String>, String> {
                Ok(Some(String::new()))
            }
            fn metainfo(&self, _: ruya_flatpak::Installation, _: &str) -> Option<String> {
                None
            }
        }
        const SYSTEMS: &str =
            "[[system]]\nid = \"megadrive\"\nname = \"Mega Drive\"\nlibretro = \"M\"\n";
        let lib = LibraryIface::new(Sources {
            lister: Box::new(Nothing),
            play_root: console.system(),
            play_runners: "/nonexistent".into(),
            choices_dir: state.to_path_buf(),
            systems: Some(Systems::parse(SYSTEMS).unwrap()),
        });
        for item in &flatpak {
            let id = item.id.strip_prefix(ruya_ids::FLATPAK_ITEM).unwrap();
            console.deploy(id, "flathub", &commit('a'));
        }
        lib.show_flatpak(Scan::whole(flatpak));
        lib.set_roms(roms);
        lib
    }

    fn emulator(id: &str) -> Item {
        Item {
            id: format!("flatpak:{id}"),
            title: id.into(),
            systems: vec!["megadrive".into()],
            ..item(None)
        }
    }

    /// [app, kind, chosen, default] of PlayWithCandidates for p1.
    fn listed(lib: &LibraryIface, item: &str) -> Vec<(String, &'static str, bool, bool)> {
        zbus::block_on(lib.play_with_choices("p1", item))
            .unwrap()
            .into_iter()
            .map(|c| {
                let kind = c.candidate.kind.as_str();
                (c.candidate.app, kind, c.chosen, c.default.is_some())
            })
            .collect()
    }

    fn play(lib: &LibraryIface, profile: &str, item: &str) -> Result<(String, Origin), Status> {
        zbus::block_on(lib.play_with_app(profile, item))
    }

    fn set(lib: &LibraryIface, key: &str, app: &str) -> Result<bool, Status> {
        lib.store_play_with("p1", key, app, false, false)
    }

    const DX: &str = "play.org.example.dx";
    const MEGADRIVE: &str = "system:megadrive";

    #[test]
    fn a_port_is_a_candidate_for_its_rom_and_never_for_the_system() {
        let Some(console) = Console::new() else {
            return;
        };
        let state = tempfile::tempdir().unwrap();
        let (own, other) = (
            entry(1, "megadrive", Some(A)),
            entry(2, "megadrive", Some(B)),
        );
        // Whatever its metainfo declares, a port plays its one game.
        let mut dx = port("org.example.dx", &[A]);
        dx.systems = vec!["megadrive".into()];
        let lib = library(
            &console,
            state.path(),
            vec![dx],
            vec![own.clone(), other.clone()],
        );
        let rom_key = play_with::item_key(&own.id);
        assert_eq!(listed(&lib, &own.id), [(DX.into(), "port", true, false)]);
        assert_eq!(
            play(&lib, "p1", &own.id),
            Ok((DX.into(), Origin::Only)),
            "the only candidate, which is no choice of the player (A13.3)"
        );
        assert!(listed(&lib, &other.id).is_empty());
        assert!(listed(&lib, MEGADRIVE).is_empty());
        assert_eq!(play(&lib, "p1", MEGADRIVE), Err(Status::NoApp));

        let refused = Err(Status::Invalid);
        assert_eq!(set(&lib, MEGADRIVE, DX), refused);
        assert_eq!(set(&lib, &play_with::item_key(&other.id), DX), refused);
        assert_eq!(set(&lib, &rom_key, DX), Ok(true));
        assert_eq!(play(&lib, "p1", &own.id), Ok((DX.into(), Origin::Item)));
    }

    #[test]
    fn a_port_stands_beside_the_systems_apps_and_leaves_their_default_alone() {
        let Some(console) = Console::new() else {
            return;
        };
        let state = tempfile::tempdir().unwrap();
        let rom = entry(1, "megadrive", Some(B));
        // The dump the package labels, not its first one.
        let dx = labelled("org.example.dx", &[(A, None), (B, Some("Europe, Rev 1"))]);
        let lib = library(
            &console,
            state.path(),
            vec![dx, emulator("x.y.Emu")],
            vec![rom.clone()],
        );
        assert_eq!(
            listed(&lib, &rom.id),
            [
                ("x.y.Emu".into(), "emulator", false, true),
                (DX.into(), "port", false, false)
            ],
            "two candidates and nothing chosen; the system's only app is its default"
        );
        assert_eq!(play(&lib, "p1", &rom.id), Err(Status::NoApp));
        assert_eq!(
            listed(&lib, MEGADRIVE),
            [("x.y.Emu".into(), "emulator", true, true)]
        );

        assert_eq!(set(&lib, MEGADRIVE, "x.y.Emu"), Ok(true));
        assert_eq!(
            play(&lib, "p1", &rom.id),
            Ok(("x.y.Emu".into(), Origin::System))
        );
        assert_eq!(set(&lib, &play_with::item_key(&rom.id), DX), Ok(true));
        assert_eq!(
            listed(&lib, &rom.id),
            [
                ("x.y.Emu".into(), "emulator", false, true),
                (DX.into(), "port", true, false)
            ]
        );
    }

    #[test]
    fn two_ports_of_one_rom_are_both_offered() {
        let Some(console) = Console::new() else {
            return;
        };
        let state = tempfile::tempdir().unwrap();
        let rom = entry(1, "megadrive", Some(A));
        let lib = library(
            &console,
            state.path(),
            vec![
                port("org.example.remix", &[A]),
                port("org.example.dx", &[A]),
            ],
            vec![rom.clone()],
        );
        assert_eq!(
            listed(&lib, &rom.id),
            [
                (DX.into(), "port", false, false),
                ("play.org.example.remix".into(), "port", false, false)
            ]
        );
        assert_eq!(play(&lib, "p1", &rom.id), Err(Status::NoApp));
    }

    #[test]
    fn a_chosen_port_counts_only_while_it_is_there_and_made_for_the_rom() {
        let Some(console) = Console::new() else {
            return;
        };
        let state = tempfile::tempdir().unwrap();
        let rom = entry(1, "megadrive", Some(A));
        let lib = library(
            &console,
            state.path(),
            vec![port("org.example.dx", &[A])],
            vec![rom.clone()],
        );
        assert_eq!(set(&lib, &play_with::item_key(&rom.id), DX), Ok(true));
        let chosen = Ok((DX.to_owned(), Origin::Item));
        let show = |flatpak| lib.show_flatpak(Scan::whole(flatpak));

        show(vec![]);
        let gone = play(&lib, "p1", &rom.id);
        assert_eq!(gone, Err(Status::NoApp), "not in the list");
        show(vec![port("org.example.dx", &[B]), emulator("x.y.Emu")]);
        assert_eq!(
            play(&lib, "p1", &rom.id),
            Ok(("x.y.Emu".into(), Origin::Only)),
            "an update asks for another dump: the player is asked again"
        );
        show(vec![port("org.example.dx", &[A])]);
        assert_eq!(play(&lib, "p1", &rom.id), chosen, "back");

        lib.set_roms(vec![]);
        let deleted = play(&lib, "p1", &rom.id);
        assert_eq!(deleted, Err(Status::Unknown), "the entry was deleted");
        lib.set_roms(vec![rom.clone()]);
        assert_eq!(play(&lib, "p1", &rom.id), chosen);
    }

    fn item(play: Option<PlayInfo>) -> Item {
        Item {
            id: "flatpak:play.a".into(),
            kind: Kind::Game,
            title: "A".into(),
            source: Source::Flatpak,
            launch: "flatpak:play.a".into(),
            art: Vec::new(),
            last_played: 0,
            added: 0,
            play,
            declared: Vec::new(),
            rom: None,
            systems: Vec::new(),
            image: false,
            emulator: false,
            remote: String::new(),
        }
    }

    /// Which keys exist is the contract test's (tests/contract.rs); this is what it cannot see:
    /// the extra keys are absent for a plain item and for the fields a .play app does not have.
    #[test]
    fn the_extra_keys_are_absent_for_a_plain_item_and_for_what_a_play_app_lacks() {
        let game = |play| games::group(&[item(play)], &GameChoices::default()).remove(0);
        let plain = record(&game(None));
        assert!(["play", "genres", "players", "play_tier"]
            .iter()
            .all(|k| !plain.contains_key(*k)));
        let bare = record(&game(Some(PlayInfo::default())));
        assert!(bool::try_from(bare["play"].try_clone().unwrap()).unwrap());
        for key in [
            "players",
            "controller",
            "age_rating",
            "play_tier",
            "play_signer",
            "play_signer_key_id",
            "play_screenshots",
            "play_runner",
            "play_runner_source",
            "play_runner_tested",
            "play_resolve_error",
            "play_resolve_code",
            "play_fallback",
        ] {
            assert!(!bare.contains_key(key), "{key}");
        }
    }

    /// RUY-2303: the shell shows the controller row by `controller_choice` alone, and words it by `windows` and
    /// `runs_games`.
    #[test]
    fn a_record_says_whether_its_controller_is_asked_about_for_windows_and_for_every_game_it_runs()
    {
        let named = |id: &str, source, kind, play| Item {
            id: id.into(),
            source,
            kind,
            ..item(play)
        };
        let linux = PlayInfo {
            runner_kind: Some("native".into()),
            ..PlayInfo::default()
        };
        let wine = PlayInfo {
            runner_kind: Some("wine".into()),
            ..PlayInfo::default()
        };
        let racer = named(
            "flatpak:org.example.Racer",
            Source::Flatpak,
            Kind::Game,
            None,
        );
        let hopper = named(
            "flatpak:play.com.example.hopper",
            Source::Flatpak,
            Kind::Game,
            Some(wine),
        );
        let port = named(
            "flatpak:play.com.example.port",
            Source::Flatpak,
            Kind::Game,
            Some(linux),
        );
        let heroic = named(
            "flatpak:com.heroicgameslauncher.hgl",
            Source::Flatpak,
            Kind::Game,
            None,
        );
        let lutris = named(
            "flatpak:net.lutris.Lutris",
            Source::Flatpak,
            Kind::Game,
            None,
        );
        let mut duck = named(
            "flatpak:org.example.DuckStation",
            Source::Flatpak,
            Kind::App,
            None,
        );
        duck.systems = vec!["psx".into()];
        let cartridge = named(
            "flatpak:play.com.example.cartridge",
            Source::Flatpak,
            Kind::Game,
            Some(PlayInfo {
                runner_kind: Some("emulator".into()),
                ..PlayInfo::default()
            }),
        );
        let steam = named("steam:730", Source::Steam, Kind::Game, None);
        let rom = named(
            "rom:0123456789abcdef0123456789abcdef",
            Source::Rom,
            Kind::Game,
            None,
        );
        let browser = named(
            "flatpak:org.example.Browser",
            Source::Flatpak,
            Kind::App,
            None,
        );
        let said = |record: &Dict| {
            ["controller_choice", "windows", "runs_games"].map(|key| {
                record
                    .get(key)
                    .map(|v| bool::try_from(v.try_clone().unwrap()).unwrap())
            })
        };
        let of = |items: &[Item], choices: &GameChoices| {
            said(&record(&games::group(items, choices).remove(0)))
        };
        for (one, wanted) in [
            (&racer, [Some(true), None, None]),
            (&port, [Some(true), None, None]),
            (&hopper, [Some(true), Some(true), None]),
            // One game, packaged with its emulator.
            (&cartridge, [Some(true), None, None]),
            (&duck, [Some(true), None, Some(true)]),
            (&heroic, [Some(true), Some(true), Some(true)]),
            (&lutris, [Some(true), Some(true), Some(true)]),
            (&steam, [None, None, None]),
            (&rom, [None, None, None]),
            (&browser, [None, None, None]),
        ] {
            assert_eq!(
                of(std::slice::from_ref(one), &GameChoices::default()),
                wanted,
                "{}",
                one.id
            );
        }
        // Two installations: the one Play uses.
        for (preferred, wanted) in [
            (&racer, [Some(true), None, None]),
            (&steam, [None, None, None]),
        ] {
            let choices = GameChoices {
                links: [(racer.id.clone(), vec![steam.id.clone()])].into(),
                preferred: [(racer.id.clone(), preferred.id.clone())].into(),
            };
            assert_eq!(
                of(&[racer.clone(), steam.clone()], &choices),
                wanted,
                "{}",
                preferred.id
            );
        }
    }
}
