//! RUY-2423 acceptance: no build of a `.play` app that is not installed stays in the repo past
//! the next start. What a cut Remove or a failed install left is deleted and pruned; deployed apps,
//! refs of another form and a repo whose apps are not known are left alone.

mod common;

use common::*;
use ruya_play::core::fakes::FnHooks;
use ruya_play::service::commit::{self, FlatpakCommit, Paths};
use ruya_play::{Commit, Step};
use std::collections::BTreeSet;
use std::path::PathBuf;
use std::sync::{mpsc, Arc, Mutex};
use std::time::Duration;

const GONE: &str = "com.example.gone";
const KEPT: &str = "com.example.kept";

/// A repo of refs behind the commit's command lines: lists and deletes them, records every call,
/// and fails a command that holds the word `fail`.
#[derive(Default)]
struct Repo {
    refs: Mutex<BTreeSet<String>>,
    calls: Mutex<Vec<Vec<String>>>,
    fail: Mutex<Option<&'static str>>,
    /// The commit's marker of an owed prune.
    marker: PathBuf,
    /// Each command that moves or drops refs or objects, with whether the marker stood then.
    marked: Mutex<Vec<(&'static str, bool)>>,
}

impl commit::Runner for Repo {
    fn run(&self, argv: &[String]) -> Result<String, String> {
        self.calls.lock().unwrap().push(argv.to_vec());
        for (word, is) in [
            ("delete", "--delete"),
            ("create", "--create="),
            ("prune", "prune"),
        ] {
            if argv
                .iter()
                .any(|a| a == is || (is.ends_with('=') && a.starts_with(is)))
            {
                self.marked
                    .lock()
                    .unwrap()
                    .push((word, self.marker.exists()));
            }
        }
        if argv[0] == "flatpak" && argv[1] == "info" {
            return Ok(format!("{}\n", "ab".repeat(32)));
        }
        if let Some(word) = *self.fail.lock().unwrap() {
            if argv.iter().any(|a| a == word) {
                return Err(format!("{word} failed"));
            }
        }
        if argv[0] != "ostree" || argv[1] != "refs" {
            return Ok(String::new());
        }
        let mut refs = self.refs.lock().unwrap();
        match argv.iter().position(|a| a == "--delete") {
            Some(at) => {
                for name in &argv[at + 1..] {
                    refs.remove(name);
                }
                Ok(String::new())
            }
            None => Ok(refs.iter().map(|r| format!("{r}\n")).collect()),
        }
    }
}

/// A commit over a [`Repo`] that holds `refs`, with its state in a temporary folder.
struct Console {
    state: tempfile::TempDir,
    repo: Arc<Repo>,
    flatpak: FlatpakCommit,
}

impl Console {
    fn with(refs: &[String]) -> Console {
        let state = tempfile::tempdir().unwrap();
        let paths = Paths::under(state.path());
        std::fs::create_dir_all(&paths.repo).unwrap();
        std::fs::write(paths.repo.join("config"), b"").unwrap();
        let repo = Arc::new(Repo {
            marker: paths.unpruned.clone(),
            ..Repo::default()
        });
        repo.refs.lock().unwrap().extend(refs.iter().cloned());
        let flatpak = FlatpakCommit::new(state.path(), Box::new(repo.clone()));
        Console {
            state,
            repo,
            flatpak,
        }
    }

    fn paths(&self) -> Paths {
        Paths::under(self.state.path())
    }

    /// The next start: only [`KEPT`] is deployed. The calls of the clean-up alone.
    fn start(&self) -> (Vec<String>, Vec<Vec<String>>) {
        *self.repo.fail.lock().unwrap() = None;
        self.repo.calls.lock().unwrap().clear();
        let gone = self.flatpak.clean_repo(&|id| id == KEPT).unwrap();
        (gone, self.repo.calls.lock().unwrap().clone())
    }

    fn refs(&self) -> Vec<String> {
        self.repo.refs.lock().unwrap().iter().cloned().collect()
    }

    fn owes_a_prune(&self) -> bool {
        self.paths().unpruned.exists()
    }
}

fn both(id: &str) -> [String; 2] {
    [commit::app_ref(id), commit::previous_ref(id)]
}

#[test]
fn the_builds_of_apps_that_are_not_deployed_go_and_are_pruned_once() {
    // A Remove cut after its uninstall, or a new app whose install failed after its export.
    let foreign = [
        "app/org.other.App/x86_64/stable",
        "app/play.com.example.gone/aarch64/stable",
        "app/play.com.example.gone/x86_64/beta",
        "app/play./x86_64/stable",
        "appstream/x86_64",
        "ostree-metadata",
        "ruyaos/previous/org.other.App",
        "ruyaos/previousplay.com.example.gone",
    ]
    .map(String::from);
    let mut refs = foreign.to_vec();
    refs.extend(both(GONE));
    refs.extend(both(KEPT));
    refs.push(commit::app_ref("com.example.failed"));
    let c = Console::with(&refs);
    let (gone, calls) = c.start();
    let mut want = vec![commit::app_ref("com.example.failed"), commit::app_ref(GONE)];
    want.push(commit::previous_ref(GONE));
    assert_eq!(gone, want);
    assert_eq!(
        calls,
        [
            commit::list_refs(&c.paths()),
            commit::delete_refs(&c.paths(), &want),
            commit::prune(&c.paths()),
        ]
    );
    let mut left = foreign.to_vec();
    left.extend(both(KEPT));
    left.sort();
    assert_eq!(c.refs(), left);
    assert!(!c.owes_a_prune());
}

#[test]
fn with_nothing_to_clean_there_is_one_listing_and_no_prune() {
    let c = Console::with(&both(KEPT));
    let (gone, calls) = c.start();
    assert!(gone.is_empty());
    assert_eq!(calls, [commit::list_refs(&c.paths())]);

    // A console that never committed has no repo: nothing runs.
    std::fs::remove_file(c.paths().repo.join("config")).unwrap();
    assert_eq!(c.start().1, Vec::<Vec<String>>::new());
}

#[test]
fn a_remove_cut_during_its_prune_is_pruned_at_the_next_start() {
    let c = Console::with(&both(GONE));
    *c.repo.fail.lock().unwrap() = Some("prune");
    c.flatpak.uninstall(GONE).unwrap();
    assert!(c.refs().is_empty(), "no ref is left to notice it by");
    assert!(c.owes_a_prune());
    let (gone, calls) = c.start();
    assert!(gone.is_empty());
    assert_eq!(
        calls,
        [commit::list_refs(&c.paths()), commit::prune(&c.paths())]
    );
    assert!(!c.owes_a_prune());
    assert_eq!(c.start().1, [commit::list_refs(&c.paths())], "once");
}

#[test]
fn a_remove_whose_refs_stayed_is_finished_at_the_next_start() {
    let c = Console::with(&both(GONE));
    *c.repo.fail.lock().unwrap() = Some("--delete");
    c.flatpak.uninstall(GONE).unwrap();
    assert_eq!(c.refs().len(), 2);
    assert_eq!(c.start().0, both(GONE));
    assert!(c.refs().is_empty());
    assert!(!c.owes_a_prune());
}

#[test]
fn every_prune_that_is_owed_is_marked_and_a_good_one_clears_it() {
    let c = Console::with(&both(KEPT));
    *c.repo.fail.lock().unwrap() = Some("prune");
    c.flatpak.drop_previous(KEPT).unwrap();
    assert!(c.owes_a_prune(), "after a rollback");

    // A good Remove leaves no marker.
    *c.repo.fail.lock().unwrap() = None;
    c.flatpak.uninstall(KEPT).unwrap();
    assert!(!c.owes_a_prune());
}

#[test]
fn the_marker_stands_before_any_ref_goes_or_moves() {
    type Change = fn(&FlatpakCommit);
    let changes: [(&str, Change, &str); 4] = [
        ("uninstall", |f| f.uninstall(GONE).unwrap(), "delete"),
        (
            "clean_repo",
            |f| assert!(!f.clean_repo(&|_| false).unwrap().is_empty()),
            "delete",
        ),
        (
            "drop_previous",
            |f| f.drop_previous(KEPT).unwrap(),
            "delete",
        ),
        (
            "keep_previous",
            |f| assert!(f.keep_previous(KEPT).unwrap()),
            "create",
        ),
    ];
    for (what, change, first) in changes {
        let mut refs = both(GONE).to_vec();
        refs.extend(both(KEPT));
        let c = Console::with(&refs);
        change(&c.flatpak);
        assert_eq!(
            *c.repo.marked.lock().unwrap(),
            [(first, true), ("prune", true)],
            "{what}"
        );
    }
}

#[test]
fn a_repo_that_cannot_be_listed_loses_nothing() {
    let c = Console::with(&both(GONE));
    *c.repo.fail.lock().unwrap() = Some("refs");
    assert!(c.flatpak.clean_repo(&|_| false).is_err());
    assert_eq!(c.repo.calls.lock().unwrap().len(), 1);
    assert_eq!(c.refs().len(), 2);
}

/// The kept builds of the recording commit stand for the repo here.
fn with_builds(h: &Harness, ids: &[&str]) {
    for id in ids {
        std::fs::create_dir_all(h.commit.repo.as_ref().unwrap().join(id)).unwrap();
    }
}

fn rollbacks() -> Setup {
    Setup {
        rollbacks: true,
        ..Setup::default()
    }
}

#[test]
fn the_importer_asks_the_installation_which_apps_are_deployed() {
    let h = rollbacks().build();
    deploy(&h, KEPT, &game());
    // Deployed from another remote: still deployed, so nothing of it is touched.
    deploy(&h, "com.example.foreign", &game());
    write_deploy(&h.cfg.flatpak, "com.example.foreign", "flathub");
    with_builds(&h, &[GONE, KEPT, "com.example.foreign"]);
    assert_eq!(h.importer.clean_repo().unwrap(), vec![GONE.to_string()]);
    assert!(h.commit.kept(KEPT).is_some());
    assert!(h.commit.kept("com.example.foreign").is_some());
}

#[test]
fn nothing_is_cleaned_while_the_installed_apps_cannot_be_listed() {
    let h = rollbacks().build();
    with_builds(&h, &[GONE]);
    let unlisted = Err(std::io::Error::from(std::io::ErrorKind::PermissionDenied));
    assert!(h.importer.reconcile_listed(unlisted).is_err());
    assert!(h.importer.clean_repo().unwrap().is_empty());
    assert!(h.commit.repo_calls().is_empty());
    assert!(h.commit.kept(GONE).is_some());
}

#[test]
fn the_clean_up_waits_for_a_running_job() {
    let (reached_tx, reached) = mpsc::channel::<()>();
    let (go, go_rx) = mpsc::channel::<()>();
    let (reached_tx, go_rx) = (Mutex::new(reached_tx), Mutex::new(go_rx));
    let mut setup = Setup::with(Pkg::signed(&game()));
    setup.hooks = Box::new(FnHooks(move |_job: &str, step: &Step<'_>| {
        if *step == Step::BeforeUnpack {
            reached_tx.lock().unwrap().send(()).unwrap();
            go_rx.lock().unwrap().recv().unwrap();
        }
    }));
    let h = setup.build();
    h.importer.queue_install(&pkg_path("game.play"), true);
    std::thread::scope(|s| {
        let job = s.spawn(|| h.importer.run_next(&mut |_| {}));
        reached.recv().unwrap();
        let (done_tx, done) = mpsc::channel();
        let cleaner = &h.importer;
        s.spawn(move || done_tx.send(cleaner.clean_repo().is_ok()));
        let early = done.recv_timeout(Duration::from_millis(300));
        go.send(()).unwrap(); // before any assertion: a panic must not leave the install waiting
        job.join().unwrap();
        assert!(early.is_err(), "it ran beside the install");
        assert!(done.recv().unwrap());
    });
}
