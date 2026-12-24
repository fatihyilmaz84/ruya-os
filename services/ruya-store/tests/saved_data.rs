//! What an uninstall leaves of an app's saves (RUY-2244): on real folders, with the real `Saves1` where a run is out.

use std::cell::RefCell;
use std::fs;
use std::path::Path;

use futures_lite::{future::block_on, StreamExt};
use ruya_contract_test::pair::{served, within_a_minute};
use ruya_saves::dbus::{SavesIface, OBJECT_PATH};
use ruya_saves::service::Saves;
use ruya_store::flatpak::Operation;
use ruya_store::saved_data::{finish, forget, Console, Home};
use serde::{de::DeserializeOwned, Serialize};
use tempfile::TempDir;
use zbus::zvariant::{DynamicType, Type};
use zbus::{Connection, MessageStream};

const APP: &str = "org.example.Game";
const OTHER: &str = "org.example.Game2";
const DATA: &str = ".var/app/org.example.Game";
const STORE: &str = ".local/state/ruyaos/saves/org.example.Game";
const MANIFEST: &str = "versions/1-x/manifest.json";

struct World {
    homes: TempDir,
    forgets: Result<String, String>,
    /// What was asked for, in its order; paths below the homes.
    log: RefCell<Vec<String>>,
    /// Written by a run that Forget did not end while its store was being emptied.
    late: RefCell<Option<&'static str>>,
}

/// p1 has the app's data and versions, p2 its versions alone, p3 its data alone; each has another app's too.
fn world(forgets: Result<&str, &str>) -> World {
    let homes = tempfile::tempdir().unwrap();
    let write = |home: &str, folder: &str, file: &str| {
        let file = homes.path().join(home).join(folder).join(file);
        fs::create_dir_all(file.parent().unwrap()).unwrap();
        fs::write(file, "x").unwrap();
    };
    for (home, data, store) in [("p1", true, true), ("p2", false, true), ("p3", true, false)] {
        if data {
            write(home, DATA, "data/save.dat");
        }
        if store {
            write(home, STORE, MANIFEST);
        }
        write(home, &DATA.replace(APP, OTHER), "data/save.dat");
        write(home, &STORE.replace(APP, OTHER), MANIFEST);
    }
    World {
        homes,
        forgets: forgets.map(str::to_owned).map_err(str::to_owned),
        log: RefCell::default(),
        late: RefCell::default(),
    }
}

impl World {
    fn uninstall(&self, id: &str, delete_data: bool) {
        let id = id.to_owned();
        finish(&Operation::Uninstall { id, delete_data }, self);
    }

    fn has(&self, home: &str, folder: &str) -> bool {
        self.homes.path().join(home).join(folder).exists()
    }

    /// The homes that still have `folder`.
    fn with(&self, folder: &str) -> Vec<&str> {
        let homes = ["p1", "p2", "p3"].into_iter();
        homes.filter(|home| self.has(home, folder)).collect()
    }

    fn assert_all_gone_but_the_other_app(&self) {
        assert_eq!((self.with(DATA), self.with(STORE)), (vec![], vec![]));
        for folder in [DATA, STORE] {
            let other = folder.replace(APP, OTHER);
            assert_eq!(self.with(&other), ["p1", "p2", "p3"]);
        }
    }
}

impl Console for World {
    fn forget(&self, id: &str) -> Result<String, String> {
        self.log.borrow_mut().push(format!("forget {id}"));
        self.forgets.clone()
    }

    fn homes(&self) -> Vec<Home> {
        let home = |(uid, name)| Home {
            path: self.homes.path().join(name),
            uid,
            gid: uid,
        };
        [(1001, "p1"), (1002, "p2"), (1003, "p3")].map(home).into()
    }

    fn remove(&self, path: &Path, home: &Home) {
        assert!(path.starts_with(&home.path));
        let shown = path.strip_prefix(self.homes.path()).unwrap();
        let shown = shown.to_str().unwrap().replace('\\', "/");
        fs::remove_dir_all(path).unwrap();
        if shown.ends_with(STORE) {
            if let Some(file) = self.late.take() {
                let file = path.join(file);
                fs::create_dir_all(file.parent().unwrap()).unwrap();
                fs::write(file, "x").unwrap();
            }
        }
        self.log.borrow_mut().push(format!("{} {shown}", home.uid));
    }
}

#[test]
fn with_the_switch_data_and_versions_go_in_every_home_after_the_runs_ended() {
    let world = world(Ok("ok"));
    world.uninstall(APP, true);
    world.assert_all_gone_but_the_other_app();
    let want = [
        format!("forget {APP}"),
        format!("1001 p1/{DATA}"),
        format!("1001 p1/{STORE}"),
        // A home without the app's folder.
        format!("1002 p2/{STORE}"),
        format!("1003 p3/{DATA}"),
    ];
    assert_eq!(*world.log.borrow(), want);
}

#[test]
fn without_the_switch_all_stay_and_nobody_is_asked() {
    let world = world(Ok("ok"));
    world.uninstall(APP, false);
    let id = APP.to_owned();
    finish(&Operation::Update { id }, &world);
    assert_eq!(world.with(DATA), ["p1", "p3"]);
    assert_eq!(world.with(STORE), ["p1", "p2"]);
    assert!(world.log.borrow().is_empty());
}

#[test]
fn a_forget_that_fails_keeps_nothing() {
    for answer in [Ok("busy"), Ok("not-allowed"), Err("no answer in 15 s")] {
        let world = world(answer);
        world.uninstall(APP, true);
        world.assert_all_gone_but_the_other_app();
    }
}

#[test]
fn what_a_run_wrote_while_its_store_was_emptied_goes_too() {
    let world = world(Ok("busy"));
    world.late.replace(Some(MANIFEST));
    world.uninstall(APP, true);
    world.assert_all_gone_but_the_other_app();
}

#[test]
fn what_is_no_app_id_removes_nothing() {
    for id in [
        "",
        ".",
        "..",
        "../../..",
        "/",
        "org.example.Game/../..",
        "*",
    ] {
        let world = world(Ok("ok"));
        world.uninstall(id, true);
        assert!(world.log.borrow().is_empty(), "{id:?}");
    }
}

/// The real `Saves1` with a run out that makes a version of the app.
struct Asks(World, Connection);

impl Console for Asks {
    fn forget(&self, id: &str) -> Result<String, String> {
        let client = self.1.clone();
        block_on(forget(async { Ok(client) }, id))
    }

    fn homes(&self) -> Vec<Home> {
        self.0.homes()
    }

    fn remove(&self, path: &Path, home: &Home) {
        self.0.remove(path, home);
    }
}

/// The agent's list: the app, with a game that changed.
fn listed() -> String {
    let left_out =
        r#"{"games":false,"slots":false,"files":false,"versions":false,"unreadable":false}"#;
    format!(
        r#"{{"app":"{APP}","journal":false,"games":[{{"game":"main","title":"Lanternfall","bytes":7,"changed_at":5,"changed":true,"too_large":false,"unreadable":false,"states_left_out":false,"slots":[]}}],"versions":[],"bytes":0,"stays":0,"full":false,"left_out":{left_out}}}
{{"end":true,"apps":1,"left_out":false,"limit":100}}
"#
    )
}

#[test]
fn an_uninstall_right_after_a_game_waits_for_its_version_run() {
    within_a_minute(async {
        let iface = SavesIface::new(Saves::new("0123456789abcdef".repeat(2)), true);
        let (_service, client) = served(OBJECT_PATH, iface).await;
        let mut signals = MessageStream::from(&client);
        let mut heard = async |member: &str| -> String {
            loop {
                let message = signals.next().await.expect("open").expect("a message");
                if message.header().member().is_some_and(|m| m == member) {
                    return message.body().deserialize().unwrap();
                }
            }
        };
        let none = Vec::<String>::new();
        let signed_in: String = call(&client, "SignedIn", &("p1", &none, &none)).await;
        assert_eq!(signed_in, "ok");
        let mut take = async || {
            let run = heard("RunWanted").await;
            let taken: Taken = call(&client, "TakeRun", &(&run,)).await;
            assert_eq!(taken.0, "ok");
            (run, taken.3)
        };
        let (list, kind) = take().await;
        assert_eq!(kind, "list");
        let listed = listed();
        let put: String = call(&client, "PutResult", &(&list, "done", listed.as_bytes())).await;
        assert_eq!(put, "ok");
        let (run, kind) = take().await;
        assert_eq!(kind, "version");

        let world = world(Ok("not asked"));
        let store = world.homes.path().join("p1").join(STORE);
        let console = Asks(world, client.clone());
        let uninstall = std::thread::spawn(move || {
            let id = APP.to_owned();
            let delete_data = true;
            finish(&Operation::Uninstall { id, delete_data }, &console);
            console
        });
        assert_eq!(heard("RunUnwanted").await, run);
        // The run still works: nothing goes before it has ended.
        assert!(store.join(MANIFEST).exists() && !uninstall.is_finished());
        let put: String = call(&client, "PutResult", &(&run, "cancelled", b"" as &[u8])).await;
        assert_eq!(put, "ok");
        let console = blocking::unblock(move || uninstall.join()).await.unwrap();
        console.0.assert_all_gone_but_the_other_app();
    });
}

/// Status, profile, app, kind and request of `TakeRun`.
type Taken = (String, String, String, String, String);

async fn call<T>(client: &Connection, member: &str, body: &(impl Serialize + DynamicType)) -> T
where
    T: DeserializeOwned + Type,
{
    let iface = Some("org.ruyaos.Saves1");
    let reply = client.call_method(None::<&str>, OBJECT_PATH, iface, member, body);
    let reply = reply.await.unwrap_or_else(|e| panic!("{member}: {e}"));
    reply.body().deserialize().unwrap()
}
