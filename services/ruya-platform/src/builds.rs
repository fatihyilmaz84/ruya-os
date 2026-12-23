//! Which build of an app is installed, and whether a stored choice is for the build that asks
//! (ADR-064 points 1, 4 and 6). An app id does not say who made the app, so each choice names the
//! build it was given for (`store::Choice`) and counts for the calling instance only when that runs
//! this commit, or another commit of the same maker (`Build::carried_to`, the one rule).
//!
//! The door reads the commit from the instance itself (`Identity::commit`); the maker it learns from
//! `Library1.InstalledApps`, and it keeps the last good list. So a choice for the calling commit
//! costs no call and needs no ruya-library. A stored allow for a commit the door has not heard of
//! costs one read of at most [`READ_LIMIT`], then it is as if it was not there; a stored no holds
//! until it is known that the app is another maker's.
//!
//! Every good list is also gone through with the stored choices ([`AppList::read`],
//! `Platform::follow_apps`): the maker's update takes them along, those of an app that is gone or
//! another maker's are deleted. No answer deletes nothing. An app whose build cannot be told now
//! (Flatpak changes it, or was stopped by a power cut) keeps its choices: no allow of it counts, a no
//! does.

use std::collections::{BTreeMap, BTreeSet};
use std::future::Future;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use futures_lite::future::Boxed;
use ruya_flatpak::maker::{Build, Carried};

use crate::door::{with, Gate, Platform};
use crate::identity::{Caller, Identity};
use crate::store::Choice;
use crate::Status;

/// The longest one read of Library1 is waited for (the installed apps here, which apps play an item
/// in `roms_manage.rs`).
pub const READ_LIMIT: Duration = Duration::from_secs(2);
/// How many earlier builds of one app are remembered: an instance may still run one of them after
/// an update.
const MAX_EARLIER: usize = 4;

/// The installed apps: app id -> its build, `None` when that cannot be told now.
pub type Apps = BTreeMap<String, Option<Build>>;

/// What the door knows of the installed apps.
#[derive(Debug, Default)]
pub struct Builds {
    /// The last good list; `None` before the first.
    installed: Option<Apps>,
    /// The builds with a maker that were installed before, of apps that still are, oldest first.
    earlier: BTreeMap<String, Vec<Build>>,
    /// (app id, commit) that a read did not settle: not asked again until the next good list.
    looked: BTreeSet<(String, String)>,
}

impl Builds {
    /// What the last good list says of `app_id`: `None` when it is not in it (or there is none).
    fn listed(&self, app_id: &str) -> Option<Option<&Build>> {
        Some(self.installed.as_ref()?.get(app_id)?.as_ref())
    }

    /// The build of `app_id` in the last good list.
    pub fn installed(&self, app_id: &str) -> Option<&Build> {
        self.listed(app_id).flatten()
    }

    /// The build of `app_id` with this `commit`, installed now or before an update; `None` too while
    /// the installed one cannot be told.
    pub fn of_commit(&self, app_id: &str, commit: &str) -> Option<&Build> {
        if self.listed(app_id) == Some(None) {
            return None;
        }
        self.installed(app_id)
            .into_iter()
            .chain(self.earlier.get(app_id).into_iter().flatten())
            .find(|build| build.commit == commit)
    }

    /// Is `choice` for the instance of `app_id` that runs `commit`? `None`: that cannot be told, a
    /// maker or the installed build is not known.
    fn is_for(&self, choice: &Choice, app_id: &str, commit: Option<&str>) -> Option<bool> {
        let (made_for, commit) = (choice.build.as_ref()?, commit?);
        if self.listed(app_id) == Some(None) {
            return None;
        }
        if made_for.commit == commit {
            return Some(true);
        }
        let running = self.of_commit(app_id, commit)?;
        Some(made_for.carried_to(Some(running)) != Carried::Not)
    }

    /// Does `choice` count for the instance of `app_id` that runs `commit`? While that cannot be
    /// told a no does and an allow does not.
    pub fn counts(&self, choice: &Choice, app_id: &str, commit: Option<&str>) -> bool {
        self.is_for(choice, app_id, commit)
            .unwrap_or(!choice.allowed)
    }

    /// Is `choice` for the installed `app_id`, as far as the last good list tells?
    pub fn is_installed(&self, app_id: &str, choice: &Choice) -> bool {
        let app = self.installed(app_id);
        let carried = choice.build.as_ref().map(|build| build.carried_to(app));
        matches!(carried, Some(Carried::To(_)))
    }

    /// Could a read of the installed apps make the allow `choice` count for that instance? Not when
    /// one was made for it already.
    pub fn worth_a_read(&self, choice: &Choice, app_id: &str, commit: &str) -> bool {
        choice.allowed
            && self.is_for(choice, app_id, Some(commit)).is_none()
            && !self
                .looked
                .contains(&(app_id.to_owned(), commit.to_owned()))
    }

    /// What becomes of `choice` for `app_id` now that `installed` is the whole list (ADR-064 point
    /// 6): the choice to keep, or `None` when it goes. A no that was given while the app was not
    /// known belongs to the installed one.
    pub fn reconciled(&self, app_id: &str, choice: &Choice) -> Option<Choice> {
        let app = self.listed(app_id)?;
        let build = match &choice.build {
            Some(made_for) => match made_for.carried_to(app) {
                Carried::To(build) => Some(build),
                Carried::Waits => Some(made_for.clone()),
                Carried::Not => return None,
            },
            None => app.cloned(),
        };
        Some(Choice {
            allowed: choice.allowed,
            build,
        })
    }

    /// `apps` is the whole list now.
    pub fn follow(&mut self, apps: Apps) {
        self.earlier.retain(|id, _| apps.contains_key(id));
        for (id, was) in self.installed.take().unwrap_or_default() {
            let Some(was) = was else { continue };
            let updated = apps.get(&id).is_some_and(|now| now.as_ref() != Some(&was));
            if updated && was.maker.is_some() {
                let earlier = self.earlier.entry(id).or_default();
                earlier.retain(|build| build.commit != was.commit);
                if earlier.len() == MAX_EARLIER {
                    earlier.remove(0);
                }
                earlier.push(was);
            }
        }
        self.installed = Some(apps);
        self.looked.clear();
    }

    /// The installed apps were asked for on behalf of `app_id` running `commit`.
    fn looked(&mut self, app_id: &str, commit: &str) {
        self.looked.insert((app_id.to_owned(), commit.to_owned()));
    }
}

/// The installed apps as ruya-library answers them (`library1.rs`; the developer mock's scenario, a
/// test's). One read at a time, so an older list never follows a newer one.
pub struct AppList {
    read: Box<dyn Fn() -> Boxed<Option<Apps>> + Send + Sync>,
    turn: async_lock::Mutex<()>,
}

impl AppList {
    /// `read` answers the whole list, or `None` when there is no complete one.
    pub fn new<F>(read: impl Fn() -> F + Send + Sync + 'static) -> AppList
    where
        F: Future<Output = Option<Apps>> + Send + 'static,
    {
        AppList {
            read: Box::new(move || Box::pin(read())),
            turn: async_lock::Mutex::new(()),
        }
    }

    /// Reads the list and brings the door and the stored choices in line with it
    /// ([`Platform::follow_apps`]). False, and nothing changed, without a complete list in time.
    pub async fn read(&self, core: &Mutex<Platform>) -> bool {
        let _turn = self.turn.lock().await;
        self.read_now(core).await
    }

    /// [`AppList::read`] for the holder of the turn.
    async fn read_now(&self, core: &Mutex<Platform>) -> bool {
        // Only what was stored before the list was asked for is judged by it.
        let held = with(core, |door| door.held_choices()).unwrap_or_default();
        match within_limit((self.read)()).await.flatten() {
            Some(apps) => with(core, |door| door.follow_apps(&held, apps)).is_some(),
            None => false,
        }
    }

    /// Waits for one read of the list while `wanted` says there is something to learn from it, a
    /// read that another call has running included; at most [`READ_LIMIT`].
    async fn learn(&self, core: &Mutex<Platform>, wanted: impl Fn(&Platform) -> bool + Send) {
        let wanted = || with(core, |door| wanted(door)).unwrap_or(false);
        if !wanted() {
            return;
        }
        let read = async {
            let _turn = self.turn.lock().await;
            // The read this one waited for may have told.
            if wanted() {
                self.read_now(core).await;
            }
        };
        within_limit(read).await;
    }

    /// Who makes a call that a stored permission may answer: [`Platform::identify_caller`], and
    /// when a stored allow may be for the instance's build but the door does not know who made that,
    /// one read of the list first. The call goes on with the returned identity.
    pub async fn enter(
        &self,
        core: &Mutex<Platform>,
        caller: &Caller<'_>,
        gate: Gate,
        now: Instant,
    ) -> Result<Identity, Status> {
        let (who, unknown) = with(core, |door| {
            let who = door.identify_caller(caller, gate, now)?;
            let unknown = door.worth_a_read(&who);
            Ok((who, unknown))
        })
        .ok_or(Status::Failed)??;
        if !unknown {
            return Ok(who);
        }
        self.learn(core, |door| door.worth_a_read(&who)).await;
        with(core, |door| {
            if let Some(commit) = who.commit() {
                door.builds_mut().looked(&who.app_id, commit);
            }
            // The wait may have outlived the connection or the profile's turn.
            door.still_admits(&who, caller.name, gate)
        })
        .ok_or(Status::Failed)??;
        Ok(who)
    }

    /// Before `SetPermission` allows something to `app_id`: the app must be known, so one read when
    /// it is not.
    pub async fn know(&self, core: &Mutex<Platform>, app_id: &str) {
        self.learn(core, |door| door.builds().installed(app_id).is_none())
            .await;
    }
}

/// `work`'s result, or `None` after [`READ_LIMIT`].
pub(crate) async fn within_limit<T>(work: impl Future<Output = T>) -> Option<T> {
    futures_lite::future::or(async { Some(work.await) }, async {
        async_io::Timer::after(READ_LIMIT).await;
        None
    })
    .await
}

/// ruya-library's answers in the tests of the door.
#[cfg(test)]
pub(crate) mod fake {
    use super::*;
    use std::sync::Arc;

    #[derive(Default)]
    struct State {
        /// `None`: no complete list.
        apps: Option<Apps>,
        /// It never answers.
        hangs: bool,
        reads: usize,
        /// Runs while the list is read.
        during: Option<Box<dyn FnMut() + Send>>,
    }

    /// Without a complete list until one is given.
    #[derive(Clone, Default)]
    pub struct Library(Arc<Mutex<State>>);

    impl Library {
        fn state(&self) -> std::sync::MutexGuard<'_, State> {
            self.0.lock().expect("library")
        }

        /// The installed apps from now on, each `(app id, commit, maker)`.
        pub fn installs(&self, apps: &[(&str, &str, Option<&str>)]) {
            self.state().apps = Some(
                apps.iter()
                    .map(|(id, commit, maker)| {
                        let build = crate::door::tests::build(commit, *maker);
                        // No commit: installed, and its build cannot be told.
                        ((*id).to_owned(), (!commit.is_empty()).then_some(build))
                    })
                    .collect(),
            );
        }

        pub fn fails(&self) {
            self.state().apps = None;
        }

        pub fn hangs(&self, hangs: bool) {
            self.state().hangs = hangs;
        }

        /// `work` runs while each list is read.
        pub fn meanwhile(&self, work: impl FnMut() + Send + 'static) {
            self.state().during = Some(Box::new(work));
        }

        /// How many lists were asked for since the last look.
        pub fn reads(&self) -> usize {
            std::mem::take(&mut self.state().reads)
        }

        pub fn list(&self) -> AppList {
            let library = self.clone();
            AppList::new(move || {
                let library = library.clone();
                async move {
                    let (hangs, apps, during) = {
                        let mut state = library.state();
                        state.reads += 1;
                        (state.hangs, state.apps.clone(), state.during.take())
                    };
                    if let Some(mut during) = during {
                        during();
                    }
                    if hangs {
                        std::future::pending::<()>().await;
                    }
                    apps
                }
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::fake::Library;
    use super::*;
    use crate::capabilities::State;
    use crate::door::tests::{build, App, Fixture, World, APP, OTHER};
    use crate::door::Manager;
    use futures_lite::future::block_on;

    const FLATHUB: Option<&str> = Some("remote:flathub");
    const GATE: Gate = Gate::ActiveProfile;

    /// Commit `n`.
    fn c(n: u8) -> String {
        format!("{n:02x}").repeat(32)
    }

    /// The door before any list, with one caller of [`APP`] per build of `commits`, and ruya-library.
    struct T {
        core: Mutex<Platform>,
        callers: Vec<App>,
        library: Library,
        apps: AppList,
        now: Instant,
        _dir: tempfile::TempDir,
    }

    fn setup(commits: &[u8]) -> T {
        let mut w = World::new();
        let callers = commits
            .iter()
            .enumerate()
            .map(|(i, n)| {
                let path = format!("/var/lib/flatpak/app/{APP}/x86_64/stable/{}/files", c(*n));
                w.app_with(1, APP, &format!("{}", i + 1), &[("app-path", Some(&path))])
            })
            .collect();
        let Fixture { mut door, dir, now } = w.door_before_profiles1();
        door.follow_profiles(crate::door::tests::known(&["p1", "p2"]), "p1", now);
        let library = Library::default();
        T {
            core: Mutex::new(door),
            callers,
            apps: library.list(),
            library,
            now,
            _dir: dir,
        }
    }

    impl T {
        fn door(&self) -> std::sync::MutexGuard<'_, Platform> {
            self.core.lock().expect("core")
        }

        fn enter(&self, i: usize) -> Identity {
            let caller = self.callers[i].caller();
            block_on(self.apps.enter(&self.core, &caller, GATE, self.now)).expect("an app")
        }

        /// What the caller `i` may do with `key`, as a call of the ROM door finds it.
        fn state(&self, i: usize, key: &str) -> State {
            let who = self.enter(i);
            self.door().use_states(&who, &[key]).expect("readable")[0]
        }

        /// The player's Always or Don't allow to a request of the caller `i`.
        fn answer(&self, i: usize, key: &str, allowed: bool) {
            let who = self.enter(i);
            let status = self
                .door()
                .answer_permission(&who, key, allowed, Manager::Shell);
            assert_eq!(status, Status::Ok);
        }

        fn installs(&self, apps: &[(&str, &str, Option<&str>)]) {
            self.library.installs(apps);
            assert!(block_on(self.apps.read(&self.core)));
            self.library.reads();
        }

        /// The build `key` of (p1, `app`) is stored for.
        fn stored(&self, app: &str, key: &str) -> Option<Choice> {
            let mut held = self.door().held_choices();
            held.get_mut("p1")?.get_mut(app)?.remove(key)
        }

        fn stored_for(&self, key: &str) -> Option<Build> {
            self.stored(APP, key)?.build
        }
    }

    /// ADR-064 point 4: the same commit asks nobody, whatever ruya-library does.
    #[test]
    fn a_choice_for_the_running_commit_needs_no_list() {
        let t = setup(&[1]);
        t.library.hangs(true);
        t.answer(0, "roms.all", true);
        t.answer(0, "roms.snes", false);
        assert_eq!(t.state(0, "roms.all"), State::Allow);
        assert_eq!(t.state(0, "roms.snes"), State::Deny);
        assert_eq!(t.library.reads(), 0);
        assert_eq!(t.stored_for("roms.all"), Some(build(&c(1), None)));
    }

    /// The first start of an update that nobody told the door of: one read, and it counts.
    #[test]
    fn the_makers_update_is_allowed_after_one_read_and_another_makers_asks() {
        for (maker, want) in [
            (FLATHUB, State::Allow),
            (None, State::Ask),
            (Some("remote:other"), State::Ask),
        ] {
            let t = setup(&[1, 2]);
            t.installs(&[(APP, &c(1), FLATHUB)]);
            t.answer(0, "roms.all", true);
            t.library.installs(&[(APP, &c(2), maker)]);
            assert_eq!(t.state(1, "roms.all"), want, "{maker:?}");
            assert_eq!(t.library.reads(), 1);
            assert_eq!(t.state(1, "roms.all"), want, "{maker:?}, again");
            assert_eq!(t.library.reads(), 0, "the list is kept");
            let kept = (want == State::Allow).then(|| build(&c(2), FLATHUB));
            assert_eq!(t.stored_for("roms.all"), kept, "{maker:?}");
        }
    }

    #[test]
    fn an_unsigned_app_asks_again_after_every_new_build_signed_or_not() {
        for maker in [None, FLATHUB] {
            let t = setup(&[1, 2]);
            t.installs(&[(APP, &c(1), None)]);
            t.answer(0, "roms.all", true);
            assert_eq!(t.state(0, "roms.all"), State::Allow);
            t.library.installs(&[(APP, &c(2), maker)]);
            assert_eq!(t.state(1, "roms.all"), State::Ask, "{maker:?}");
        }
    }

    /// Without an answer an allow is unset and a no holds; nothing is deleted.
    #[test]
    fn while_the_maker_is_not_known_a_no_holds_and_an_allow_does_not() {
        let t = setup(&[1, 2]);
        t.installs(&[(APP, &c(1), FLATHUB)]);
        t.answer(0, "roms.all", true);
        t.answer(0, "roms.snes", false);
        t.library.fails();
        assert_eq!(t.state(1, "roms.all"), State::Ask);
        assert_eq!(t.state(1, "roms.snes"), State::Deny);
        assert_eq!(t.library.reads(), 1, "asked once for this build");
        assert!(!block_on(t.apps.read(&t.core)), "no complete list");
        assert_eq!(t.stored_for("roms.all"), Some(build(&c(1), FLATHUB)));
        // The next good list settles both.
        t.installs(&[(APP, &c(2), FLATHUB)]);
        assert_eq!(t.state(1, "roms.all"), State::Allow);
        t.installs(&[(APP, &c(2), None)]);
        assert_eq!(t.state(1, "roms.snes"), State::Deny, "the same build");
    }

    /// A no is for one app too: another maker's app under its id is asked about.
    #[test]
    fn a_no_goes_with_the_app_it_was_for() {
        let t = setup(&[1, 2]);
        t.installs(&[(APP, &c(1), FLATHUB)]);
        t.answer(0, "roms.snes", false);
        t.installs(&[(APP, &c(2), Some("remote:other"))]);
        assert_eq!(t.state(1, "roms.snes"), State::Ask);
        assert_eq!(t.stored(APP, "roms.snes"), None);
    }

    /// The call is not held longer than the limit by a library that never answers.
    #[test]
    fn a_library_that_hangs_costs_one_wait() {
        let t = setup(&[1, 2]);
        t.answer(0, "roms.all", true);
        t.library.hangs(true);
        let start = Instant::now();
        assert_eq!(t.state(1, "roms.all"), State::Ask);
        let waited = start.elapsed();
        assert!(waited >= READ_LIMIT, "{waited:?}");
        assert_eq!(t.state(1, "roms.all"), State::Ask);
        assert_eq!(t.library.reads(), 1, "no second wait for this build");
    }

    /// An app without a stored allow has nothing to gain from a read.
    #[test]
    fn an_app_nobody_allowed_anything_asks_ruya_library_nothing() {
        let t = setup(&[1, 2]);
        assert_eq!(t.state(0, "roms.all"), State::Ask);
        t.answer(0, "roms.all", false);
        assert_eq!(t.state(1, "roms.all"), State::Deny);
        assert_eq!(t.library.reads(), 0);
    }

    /// An instance that was started before its app's update is still that maker's, and what the
    /// player answers it counts for the update.
    #[test]
    fn an_instance_of_the_build_before_the_update_keeps_its_permission() {
        let t = setup(&[1, 2]);
        t.installs(&[(APP, &c(1), FLATHUB)]);
        t.answer(0, "roms.all", true);
        t.installs(&[(APP, &c(2), FLATHUB)]);
        assert_eq!(t.state(0, "roms.all"), State::Allow);
        t.answer(0, "roms.snes", true);
        assert_eq!(t.state(1, "roms.snes"), State::Allow);
        assert_eq!(t.library.reads(), 0);
        // Not when the update is not known to be its maker's.
        t.installs(&[(APP, &c(3), None)]);
        assert_eq!(t.state(0, "roms.all"), State::Ask);
        // An app that was removed in between is a new one.
        t.installs(&[]);
        assert_eq!(t.door().builds().of_commit(APP, &c(1)), None);
    }

    /// Two builds of one id run beside each other: the answer given to one is not the other's.
    #[test]
    fn an_answer_to_another_makers_build_is_not_for_one_that_still_runs() {
        let t = setup(&[1, 2]);
        t.installs(&[(APP, &c(1), FLATHUB)]);
        t.installs(&[(APP, &c(2), None)]);
        t.answer(1, "roms.all", true);
        assert_eq!(t.state(1, "roms.all"), State::Allow);
        assert_eq!(t.state(0, "roms.all"), State::Ask);
        assert_eq!(t.library.reads(), 0, "both builds are known");
    }

    /// An instance that still runs a build from before an update, which the door does not know any
    /// more after a restart or knows as another maker's: its Always leaves the installed app's choice
    /// alone (the next list would delete both). Its Don't allow counts, as every no.
    #[test]
    fn an_always_of_another_build_does_not_replace_the_installed_apps_choice() {
        for known in [false, true] {
            let t = setup(&[1, 2]);
            if known {
                t.installs(&[(APP, &c(1), None)]);
                t.installs(&[(APP, &c(1), FLATHUB)]);
            }
            t.installs(&[(APP, &c(2), None)]);
            t.answer(1, "roms.all", true);
            t.answer(1, "roms.snes", false);
            t.answer(0, "roms.all", true);
            t.answer(0, "roms.snes", true);
            let installed = Some(build(&c(2), None));
            assert_eq!(t.stored_for("roms.all"), installed, "known {known}");
            assert_eq!(t.stored_for("roms.snes"), installed, "known {known}");
            assert_eq!(t.state(1, "roms.all"), State::Allow, "known {known}");
            assert_eq!(t.state(1, "roms.snes"), State::Deny, "known {known}");
            // Nothing of the installed app's to keep.
            t.answer(0, "roms.psx", true);
            assert!(t.stored_for("roms.psx").is_some_and(|b| b.commit == c(1)));
            t.answer(0, "roms.all", false);
            assert_eq!(t.state(0, "roms.all"), State::Deny, "known {known}");
        }
    }

    /// ADR-064 point 6, each case.
    #[test]
    fn a_whole_list_brings_the_stored_choices_up_to_date() {
        let t = setup(&[1]);
        t.answer(0, "roms.all", true);
        t.answer(0, "roms.snes", false);
        t.installs(&[(APP, &c(1), None), (OTHER, &c(9), FLATHUB)]);
        assert_eq!(t.stored_for("roms.all"), Some(build(&c(1), None)));
        t.installs(&[(APP, &c(1), FLATHUB), (OTHER, &c(9), FLATHUB)]);
        assert_eq!(t.stored_for("roms.all"), Some(build(&c(1), FLATHUB)));
        let set = |allowed| {
            let by = Manager::Shell;
            t.door()
                .set_permission("p1", OTHER, "roms.all", allowed, by)
        };
        assert_eq!(set(true), Status::Ok);
        t.installs(&[(APP, &c(2), FLATHUB), (OTHER, &c(8), None)]);
        assert_eq!(t.stored_for("roms.all"), Some(build(&c(2), FLATHUB)));
        assert_eq!(t.stored_for("roms.snes"), Some(build(&c(2), FLATHUB)));
        assert_eq!(t.stored(OTHER, "roms.all"), None, "another maker's");
        t.installs(&[(OTHER, &c(8), None)]);
        assert_eq!(t.stored(APP, "roms.all"), None, "removed");
        assert_eq!(t.stored(APP, "roms.snes"), None, "removed");
    }

    /// Stopped in the middle of an install or an uninstall, for good perhaps: its choices are kept,
    /// no allow counts (not even for the same commit), and the other apps go on.
    #[test]
    fn an_app_whose_build_cannot_be_told_is_asked_and_keeps_its_choices() {
        let t = setup(&[1, 2]);
        t.installs(&[(APP, &c(1), FLATHUB), (OTHER, &c(9), FLATHUB)]);
        t.answer(0, "roms.all", true);
        t.answer(0, "roms.snes", false);
        t.installs(&[(APP, "", None), (OTHER, &c(9), FLATHUB)]);
        for i in [0, 1] {
            assert_eq!(t.state(i, "roms.all"), State::Ask, "{i}");
            assert_eq!(t.state(i, "roms.snes"), State::Deny, "{i}");
            assert_eq!(t.library.reads(), 1, "{i}: once, it may be told by now");
            assert_eq!(t.state(i, "roms.all"), State::Ask, "{i}, again");
            assert_eq!(t.library.reads(), 0, "{i}, again");
        }
        assert_eq!(t.stored_for("roms.all"), Some(build(&c(1), FLATHUB)));
        assert_eq!(t.stored_for("roms.snes"), Some(build(&c(1), FLATHUB)));
        // SetPermission has no build to store an allow for.
        let by = Manager::Shell;
        let set = |app| t.door().set_permission("p1", app, "roms.nes", true, by);
        assert_eq!(set(APP), Status::Failed);
        assert_eq!(set(OTHER), Status::Ok);
        // Told again, as its maker's update: the builds before it are still known.
        t.installs(&[(APP, &c(2), FLATHUB)]);
        assert_eq!(t.state(0, "roms.all"), State::Allow);
        assert_eq!(t.state(1, "roms.all"), State::Allow);
        t.installs(&[(APP, "", None)]);
        t.installs(&[]);
        assert_eq!(t.stored(APP, "roms.all"), None, "removed after all");
    }

    /// The first list after a start: an app removed while the service was down.
    #[test]
    fn a_failed_list_deletes_nothing_and_the_first_whole_one_clears_a_removed_app() {
        let t = setup(&[1]);
        t.answer(0, "roms.all", true);
        assert!(!block_on(t.apps.read(&t.core)));
        assert!(t.stored(APP, "roms.all").is_some());
        t.installs(&[]);
        assert_eq!(t.stored(APP, "roms.all"), None);
    }

    /// The list says what was installed when it was read, not what the player answered meanwhile.
    #[test]
    fn a_choice_stored_while_the_list_is_read_stays() {
        let t = std::sync::Arc::new(setup(&[1]));
        t.answer(0, "roms.snes", true);
        t.library.installs(&[]);
        let during = std::sync::Arc::downgrade(&t);
        t.library.meanwhile(move || {
            let t = during.upgrade().expect("alive");
            t.answer(0, "roms.all", true);
        });
        assert!(block_on(t.apps.read(&t.core)));
        assert!(t.stored(APP, "roms.all").is_some());
        assert_eq!(t.stored(APP, "roms.snes"), None);
    }

    /// SetPermission has no instance: it is for the installed app, and an allow needs to know it.
    #[test]
    fn set_permission_is_for_the_installed_app() {
        let t = setup(&[1]);
        let set = |allowed| {
            if allowed {
                block_on(t.apps.know(&t.core, APP));
            }
            let by = Manager::Shell;
            t.door().set_permission("p1", APP, "roms.all", allowed, by)
        };
        assert_eq!(set(true), Status::Failed);
        assert_eq!(t.stored(APP, "roms.all"), None);
        assert_eq!(set(false), Status::Ok);
        assert_eq!(t.state(0, "roms.all"), State::Deny, "a no is stored anyway");
        assert_eq!(t.stored_for("roms.all"), None);
        t.library.reads();
        t.library.installs(&[(APP, &c(1), None)]);
        assert_eq!(set(true), Status::Ok);
        assert_eq!(t.library.reads(), 1);
        assert_eq!(t.stored_for("roms.all"), Some(build(&c(1), None)));
        assert_eq!(set(true), Status::Ok);
        assert_eq!(t.library.reads(), 0, "it is known");
    }

    /// A no given while the app was not known is the installed app's from the next list on.
    #[test]
    fn a_no_for_an_unknown_build_gets_the_installed_one() {
        let t = setup(&[1]);
        let by = Manager::Shell;
        let set = t.door().set_permission("p1", APP, "roms.all", false, by);
        assert_eq!(set, Status::Ok);
        t.installs(&[(APP, &c(1), FLATHUB)]);
        assert_eq!(t.stored_for("roms.all"), Some(build(&c(1), FLATHUB)));
    }

    /// The wait may outlive the connection, or the profile's turn.
    #[test]
    fn a_call_whose_caller_left_during_the_wait_is_refused() {
        for (switched, want) in [(false, Status::NotAnApp), (true, Status::NotAllowed)] {
            let t = std::sync::Arc::new(setup(&[1, 2]));
            t.answer(0, "roms.all", true);
            t.library.installs(&[(APP, &c(2), FLATHUB)]);
            let during = std::sync::Arc::downgrade(&t);
            t.library.meanwhile(move || {
                let t = during.upgrade().expect("alive");
                let mut door = t.door();
                if switched {
                    let known = crate::door::tests::known(&["p1", "p2"]);
                    door.follow_profiles(known, "p2", t.now);
                } else {
                    door.name_gone(&t.callers[1].name, t.now);
                }
            });
            let caller = t.callers[1].caller();
            let entered = block_on(t.apps.enter(&t.core, &caller, GATE, t.now));
            assert_eq!(entered.err(), Some(want));
        }
    }

    /// What a portal sub-sandbox's `.flatpak-info` holds (read on the test machine, Flatpak
    /// 1.18.6): its own files under `app-path`, the app's under `original-app-path`; the app may
    /// choose the first and never the second.
    #[test]
    fn a_sub_sandbox_is_its_apps_build_whatever_files_it_runs() {
        let deployed = format!("/var/lib/flatpak/app/{APP}/x86_64/stable/{}/files", c(1));
        let other = format!("/var/lib/flatpak/app/{APP}/x86_64/stable/{}/files", c(2));
        let own = format!("/var/home/ruya-p1/.var/app/{APP}/cache/fake");
        type Keys<'a> = &'a [(&'a str, Option<&'a str>)];
        let rows: [(Keys, _); 5] = [
            (&[("app-path", Some(&deployed))], Some(c(1))),
            (
                &[
                    ("app-path", Some(&own)),
                    ("original-app-path", Some(&deployed)),
                ],
                Some(c(1)),
            ),
            (
                &[
                    ("app-path", Some(&other)),
                    ("original-app-path", Some(&deployed)),
                ],
                Some(c(1)),
            ),
            (
                &[("app-path", None), ("original-app-path", Some(&deployed))],
                Some(c(1)),
            ),
            (&[("app-path", Some(&own))], None),
        ];
        for (keys, want) in rows {
            let mut w = World::new();
            let app = w.app_with(1, APP, "1", keys);
            let mut f = w.door();
            let who = f.door.identify_caller(&app.caller(), GATE, f.now);
            assert_eq!(who.expect("an app").commit(), want.as_deref(), "{keys:?}");
        }
    }

    /// An instance without a deployment's path has no build: nothing it was allowed is for it, and
    /// a no is.
    #[test]
    fn an_instance_of_no_known_build_is_allowed_nothing() {
        let mut w = World::new();
        let app = w.app_with(1, APP, "1", &[("app-path", Some("/var/home/x/files"))]);
        let mut f = w.door();
        let who = f.door.identify_caller(&app.caller(), GATE, f.now);
        let who = who.expect("an app");
        let by = Manager::Shell;
        for (allowed, want) in [(true, State::Ask), (false, State::Deny)] {
            let set = f.door.set_permission("p1", APP, "roms.all", allowed, by);
            assert_eq!(set, Status::Ok);
            assert_eq!(f.door.use_states(&who, &["roms.all"]), Ok(vec![want]));
        }
        let always = f.door.answer_permission(&who, "roms.snes", true, by);
        assert_eq!(always, Status::Failed, "nothing to store it for");
    }
}
