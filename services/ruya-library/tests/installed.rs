//! ADR-064, RUY-2145: which build of an app is installed and who made it, read from installations
//! laid out as Flatpak lays them out.

use std::path::{Path, PathBuf};

use ruya_flatpak::Installation;
use ruya_library::dbus::{LibraryIface, Sources, OBJECT_PATH};
use ruya_library::flatpak::FixtureLister;
use ruya_library::installed::{Announcer, Installed};

mod common;
use common::{put, served};

const CONFIG: &str = "[core]\nrepo_version=1\n\n[remote \"flathub\"]\nurl=https://example.org/\n\n\
    [remote \"racer-origin\"]\nurl=\nxa.noenumerate=true\n\n\
    [remote \"ruyaos-play-local\"]\nurl=\nxa.noenumerate=true\n";
const PLAY: &str = "ruyaos-play-local";
const CLAIM: &str = "5b0c6f1de2a94738b1c05d9e7f3a2648";
const RACER: &str = "org.example.Racer";
const GAME: &str = "play.com.example.game";

fn commit(digit: char) -> String {
    String::from(digit).repeat(64)
}

/// A link to a folder at `at`, replacing one that is there.
fn link(target: &str, at: &Path) {
    unlink(at);
    let target: PathBuf = target.split('/').collect();
    #[cfg(unix)]
    std::os::unix::fs::symlink(target, at).unwrap();
    #[cfg(windows)]
    std::os::windows::fs::symlink_dir(target, at).unwrap();
}

fn unlink(at: &Path) {
    #[cfg(unix)]
    let _ = std::fs::remove_file(at);
    #[cfg(windows)]
    let _ = std::fs::remove_dir(at);
}

/// The two installations of a console, both there and empty.
struct Console {
    dir: tempfile::TempDir,
}

impl Console {
    /// `None` where this host lets nobody make a link (Windows without developer mode).
    fn new() -> Option<Console> {
        let dir = tempfile::tempdir().unwrap();
        #[cfg(windows)]
        if std::os::windows::fs::symlink_file("a", dir.path().join("probe")).is_err() {
            eprintln!("cannot create a symlink on this host");
            return None;
        }
        let console = Console { dir };
        put(&console.system().join("repo/config"), CONFIG.as_bytes());
        std::fs::create_dir_all(console.image()).unwrap();
        Some(console)
    }

    fn system(&self) -> PathBuf {
        self.dir.path().join("system")
    }

    fn image(&self) -> PathBuf {
        self.dir.path().join("image")
    }

    fn installed(&self) -> Installed {
        Installed::new(&self.system(), &self.image())
    }

    fn app(&self, id: &str) -> PathBuf {
        self.system().join("app").join(id)
    }

    /// Deploys `commit` of `id` from `origin` below `root` and makes it the one that runs. Its
    /// folder.
    fn deploy_in(&self, root: &Path, id: &str, origin: &str, commit: &str) -> PathBuf {
        let app = root.join("app").join(id);
        let branch = app.join("x86_64").join("stable");
        let folder = branch.join(commit);
        put(
            &folder.join("deploy"),
            format!("{origin}\0{commit}\0").as_bytes(),
        );
        link(commit, &branch.join("active"));
        link("x86_64/stable", &app.join("current"));
        folder
    }

    fn deploy(&self, id: &str, origin: &str, commit: &str) -> PathBuf {
        self.deploy_in(&self.system(), id, origin, commit)
    }

    /// The rows, `(id, installation, the commit's first digit, maker)`.
    fn rows(&self) -> Option<Vec<(String, &'static str, char, String)>> {
        let apps = self.installed().read()?;
        Some(
            apps.into_iter()
                .map(|a| {
                    let digit = a.build.commit.chars().next().unwrap();
                    assert_eq!(a.build.commit, commit(digit));
                    let maker = a.build.maker.unwrap_or_default();
                    (a.id, a.installation.word(), digit, maker)
                })
                .collect(),
        )
    }

    fn maker(&self, id: &str) -> String {
        let rows = self.rows().expect("a complete read");
        rows.into_iter().find(|r| r.0 == id).unwrap().3
    }
}

fn trust(folder: &Path, text: &str) {
    put(
        &folder.join("files/share/ruyaos/play/trust.json"),
        text.as_bytes(),
    );
}

fn signed(claim: &str) -> String {
    format!(
        r#"{{"format":1,"tier":"developer","signer_id":"3f9a41c07be2d6058e21b4a9d0c7f312","signer_name":"X","store_signed":false,"claim":"{claim}"}}"#
    )
}

#[test]
fn every_app_has_its_commit_and_its_maker() {
    let Some(c) = Console::new() else { return };
    assert_eq!(c.rows(), Some(vec![]), "nothing installed is an answer");
    c.deploy("org.example.Notes", "flathub", &commit('a'));
    c.deploy(RACER, "racer-origin", &commit('b'));
    trust(&c.deploy(GAME, PLAY, &commit('c')), &signed(CLAIM));
    c.deploy_in(&c.image(), "org.ruyaos.RomManager", "", &commit('d'));
    let row = |id: &str, inst, digit, maker: &str| (id.to_owned(), inst, digit, maker.to_owned());
    let play = format!("play:{CLAIM}");
    let want = vec![
        row("org.example.Notes", "system", 'a', "remote:flathub"),
        row(RACER, "system", 'b', ""),
        row("org.ruyaos.RomManager", "image", 'd', "image"),
        row(GAME, "system", 'c', &play),
    ];
    assert_eq!(c.rows(), Some(want.clone()));
    // An id is only listed in the installation it is run from.
    c.deploy("org.ruyaos.RomManager", "flathub", &commit('e'));
    c.deploy_in(&c.image(), RACER, "", &commit('e'));
    assert_eq!(c.rows(), Some(want));
}

#[test]
fn a_deployment_made_just_before_is_in_the_answer() {
    let Some(c) = Console::new() else { return };
    let installed = c.installed();
    c.deploy(RACER, "flathub", &commit('a'));
    let first = installed.read().unwrap();
    // The old deployment stays until the next clean-up: only `active` says which one runs.
    c.deploy(RACER, "flathub", &commit('b'));
    let second = installed.read().unwrap();
    assert_eq!(first[0].build.commit, commit('a'));
    assert_eq!(second[0].build.commit, commit('b'));
    // Another branch made current.
    let app = c.app(RACER);
    let beta = app.join("x86_64").join("beta");
    put(&beta.join(commit('c')).join("deploy"), b"flathub\0");
    link(&commit('c'), &beta.join("active"));
    link("x86_64/beta", &app.join("current"));
    assert_eq!(installed.read().unwrap()[0].build.commit, commit('c'));
    std::fs::remove_dir_all(&app).unwrap();
    assert_eq!(installed.read(), Some(vec![]));
}

#[test]
fn a_trust_record_counts_only_in_an_app_the_console_made() {
    let Some(c) = Console::new() else { return };
    // `.play` is a real domain: a remote may ship such an id with a trust.json of its own.
    trust(&c.deploy(GAME, "flathub", &commit('a')), &signed(CLAIM));
    assert_eq!(c.maker(GAME), "remote:flathub");
    trust(
        &c.deploy(GAME, "racer-origin", &commit('b')),
        &signed(CLAIM),
    );
    assert_eq!(c.maker(GAME), "");
    let ours = c.deploy(GAME, PLAY, &commit('c'));
    assert_eq!(c.maker(GAME), "", "no trust record");
    let unsigned = r#"{"format":1,"tier":"unverified","signer_id":null,"claim":null}"#;
    for bad in [
        "",
        "{",
        unsigned,
        &signed("root"),
        &signed(CLAIM).replace("\"format\":1", "\"format\":9"),
        &format!("{}{}", signed(CLAIM), " ".repeat(5000)),
    ] {
        trust(&ours, bad);
        assert_eq!(c.maker(GAME), "", "{bad:.60}");
    }
    trust(&ours, &signed(CLAIM));
    assert_eq!(c.maker(GAME), format!("play:{CLAIM}"));
}

/// A bundle's hidden remote is named after the app, so two makers' bundles would share it.
#[test]
fn a_hidden_remote_is_nobodys_name() {
    let Some(c) = Console::new() else { return };
    c.deploy(RACER, "racer-origin", &commit('a'));
    let first = c.installed().read().unwrap().remove(0).build;
    std::fs::remove_dir_all(c.app(RACER)).unwrap();
    c.deploy(RACER, "racer-origin", &commit('b'));
    let second = c.installed().read().unwrap().remove(0).build;
    assert_eq!((&first.maker, &second.maker), (&None, &None));
    assert_eq!(first.carried_to(&second), None);
}

/// Puts a folder where the file `at` was, which is unreadable as a file on every host.
fn spoil(at: &Path) {
    std::fs::remove_file(at).unwrap();
    std::fs::create_dir(at).unwrap();
}

#[test]
fn one_thing_that_cannot_be_read_is_no_answer() {
    type Spoil = fn(&Console, &Path);
    let cases: [(&str, Spoil); 9] = [
        ("no image installation", |c, _| {
            std::fs::remove_dir_all(c.image()).unwrap()
        }),
        ("no system installation", |c, _| {
            std::fs::remove_dir_all(c.system()).unwrap()
        }),
        ("no repo/config", |c, _| {
            std::fs::remove_file(c.system().join("repo/config")).unwrap()
        }),
        ("an unreadable repo/config", |c, _| {
            spoil(&c.system().join("repo/config"))
        }),
        ("a garbled repo/config", |c, _| {
            put(&c.system().join("repo/config"), b"[remote")
        }),
        ("no deploy file", |_, app| {
            std::fs::remove_file(app.join("deploy")).unwrap()
        }),
        ("an unreadable deploy file", |_, app| {
            spoil(&app.join("deploy"))
        }),
        ("a deploy file without an origin", |_, app| {
            put(&app.join("deploy"), b"flathub")
        }),
        ("a file where the apps are", |c, _| {
            std::fs::remove_dir_all(c.image().join("app")).unwrap();
            put(&c.image().join("app"), b"")
        }),
    ];
    for (what, spoil) in cases {
        let Some(c) = Console::new() else { return };
        c.deploy_in(&c.image(), "org.ruyaos.RomManager", "", &commit('d'));
        let app = c.deploy(RACER, "flathub", &commit('a'));
        assert_eq!(c.rows().unwrap().len(), 2, "{what}");
        spoil(&c, &app);
        assert_eq!(c.rows(), None, "{what}");
    }
}

/// `flatpak install --reinstall` takes the active deployment away, makes the new one and then makes
/// `current` anew: at no moment is the app one that was removed.
#[test]
fn an_app_flatpak_is_changing_is_no_answer_and_a_removed_one_is_gone() {
    let Some(c) = Console::new() else { return };
    let app = c.app(RACER);
    let branch = app.join("x86_64").join("stable");
    c.deploy(RACER, "flathub", &commit('a'));
    unlink(&branch.join("active"));
    assert_eq!(c.rows(), None, "no active commit");
    c.deploy(RACER, "flathub", &commit('b'));
    unlink(&app.join("current"));
    assert_eq!(c.rows(), None, "no current branch");
    // An uninstall's leftovers, in the order it makes them, and a reinstall that failed.
    unlink(&branch.join("active"));
    assert_eq!(c.rows(), Some(vec![]));
    std::fs::remove_dir_all(&branch).unwrap();
    link("x86_64/stable", &app.join("current"));
    assert_eq!(c.rows(), Some(vec![]));
}

#[test]
fn a_link_that_flatpak_does_not_make_is_not_followed() {
    let Some(c) = Console::new() else { return };
    let app = c.app(RACER);
    let deployment = c.deploy(RACER, "flathub", &commit('a'));
    let elsewhere = c.deploy("org.example.Notes", "flathub", &commit('b'));
    for target in [
        "../org.example.Notes/x86_64/stable",
        "x86_64",
        "x86_64/stable/active",
    ] {
        link(target, &app.join("current"));
        assert_eq!(c.rows(), None, "current -> {target}");
    }
    link("x86_64/stable", &app.join("current"));
    let active = app.join("x86_64").join("stable").join("active");
    for target in ["../../../org.example.Notes", "short"] {
        link(target, &active);
        assert_eq!(c.rows(), None, "active -> {target}");
    }
    link(&commit('a'), &active);
    assert_eq!(c.rows().unwrap().len(), 2);
    // The deployment itself a link to another app's.
    std::fs::remove_dir_all(&deployment).unwrap();
    link(&elsewhere.to_string_lossy(), &deployment);
    assert_eq!(c.rows(), None);
}

#[test]
fn the_signal_follows_a_change_of_the_answer_and_a_failed_read_is_tried_again() {
    let Some(c) = Console::new() else { return };
    let installed = c.installed();
    let mut announcer = Announcer::default();
    assert!(announcer.look(&installed, false), "the service started");
    assert!(!announcer.look(&installed, false));
    assert!(!announcer.look(&installed, true), "an icon came");
    c.deploy(RACER, "flathub", &commit('a'));
    assert!(announcer.look(&installed, true));
    let active = c.app(RACER).join("x86_64").join("stable").join("active");
    unlink(&active);
    assert!(!announcer.look(&installed, true), "nothing is known");
    link(&commit('a'), &active);
    assert!(!announcer.look(&installed, false), "read again, the same");
    unlink(&active);
    assert!(!announcer.look(&installed, true));
    c.deploy(RACER, "flathub", &commit('b'));
    assert!(
        announcer.look(&installed, false),
        "read again, another build"
    );
}

#[test]
fn installed_apps_over_the_bus() {
    let Some(c) = Console::new() else { return };
    c.deploy(RACER, "flathub", &commit('a'));
    c.deploy(GAME, PLAY, &commit('b'));
    let state = tempfile::tempdir().unwrap();
    let lib = LibraryIface::new(Sources {
        lister: Box::new(FixtureLister::new("")),
        play_root: c.system(),
        play_runners: "/nonexistent".into(),
        choices_dir: state.path().to_path_buf(),
        systems: None,
    })
    .with_image_root(&c.image());
    type Answer = (String, Vec<(String, String, String, String)>);
    futures_lite::future::block_on(async {
        let (_server, client) = served(lib).await;
        let ask = || async {
            let reply = client
                .call_method(
                    None::<&str>,
                    OBJECT_PATH,
                    Some("org.ruyaos.Library1"),
                    "InstalledApps",
                    &(),
                )
                .await
                .unwrap();
            reply.body().deserialize::<Answer>().unwrap()
        };
        let row = |id: &str, digit, maker: &str| {
            let system = Installation::System.word();
            (id.into(), system.into(), commit(digit), maker.into())
        };
        assert_eq!(
            ask().await,
            (
                "ok".into(),
                vec![row(RACER, 'a', "remote:flathub"), row(GAME, 'b', "")]
            )
        );
        std::fs::remove_dir_all(c.image()).unwrap();
        assert_eq!(ask().await, ("failed".into(), vec![]));
    });
}
