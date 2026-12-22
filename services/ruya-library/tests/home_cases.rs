//! RUY-1879: the Home calls over D-Bus, on a connected pair without a bus: the arguments in the
//! contract's order, each answer, and whether `HomeChanged` follows with the profile's id. The cases
//! (`api/cases/library-home.json`) are the ones the shell's mock is tested with too.

use futures_lite::{future, StreamExt};
use ruya_library::dbus::{LibraryIface, Sources, OBJECT_PATH};
use serde_json::Value as Json;
use zbus::connection::{socket::Channel, Builder};
use zbus::export::serde::Serialize;
use zbus::zvariant::{DynamicType, OwnedValue};
use zbus::{Connection, MessageStream};

mod common;
use common::{steam_read, Lister};

const CASES: &str = include_str!("../../../api/cases/library-home.json");
const INTERFACE: &str = "org.ruyaos.Library1";

/// The service at one end of a connected pair and its caller at the other.
struct Bus {
    server: Connection,
    client: Connection,
    messages: MessageStream,
    lister: Lister,
    items: Vec<String>,
    _state: tempfile::TempDir,
}

impl Bus {
    /// p1 signed in, with the games `items`.
    async fn new(items: Vec<String>) -> Bus {
        let state = tempfile::tempdir().unwrap();
        let lister = Lister::default();
        let lib = LibraryIface::new(Sources {
            lister: Box::new(lister.clone()),
            play_root: "/nonexistent".into(),
            play_runners: "/nonexistent".into(),
            choices_dir: state.path().to_path_buf(),
            systems: None,
        });
        lib.activate("p1").unwrap();
        let (served, called) = Channel::pair();
        let guid = zbus::Guid::generate();
        let end = |socket| {
            Builder::authenticated_socket(socket, guid.clone())
                .unwrap()
                .p2p()
        };
        let server = end(served)
            .serve_at(OBJECT_PATH, lib)
            .unwrap()
            .build()
            .await
            .unwrap();
        let client = end(called).build().await.unwrap();
        let bus = Bus {
            messages: MessageStream::from(&client),
            server,
            client,
            lister,
            items,
            _state: state,
        };
        bus.read_sources().await;
        bus
    }

    /// Complete reads of the Flatpak list and of p1's Steam games, which hold `items`.
    async fn read_sources(&self) {
        let ids = |prefix: &str| -> Vec<&str> {
            self.items
                .iter()
                .filter_map(|i| i.strip_prefix(prefix))
                .collect()
        };
        let rows: Vec<String> = ids("flatpak:")
            .iter()
            .map(|id| format!("{id}\tGame\tflathub\n"))
            .collect();
        self.lister.set(&rows.concat());
        let lib = self.server.object_server();
        let lib = lib.interface::<_, LibraryIface>(OBJECT_PATH).await.unwrap();
        let lib = lib.get().await;
        lib.refresh();
        lib.put_steam("p1", steam_read(&ids("steam:"), &[], true));
    }

    async fn reply<B: Serialize + DynamicType>(&self, method: &str, body: &B) -> zbus::Message {
        self.client
            .call_method(None::<&str>, OBJECT_PATH, Some(INTERFACE), method, body)
            .await
            .unwrap_or_else(|err| panic!("{method}: {err}"))
    }

    async fn status<B: Serialize + DynamicType>(&self, method: &str, body: &B) -> String {
        self.reply(method, body).await.body().deserialize().unwrap()
    }

    /// Calls `method` for p1 with the step's arguments.
    async fn call(&self, method: &str, args: &[Json]) -> String {
        let text = |n: usize| args[n].as_str().unwrap();
        match method {
            "SetHomeRowHidden" | "SetItemHidden" => {
                let hidden = args[1].as_bool().unwrap();
                self.status(method, &("p1", text(0), hidden)).await
            }
            "MoveHomeRow" | "MovePin" => {
                let index = args[1].as_u64().unwrap() as u32;
                self.status(method, &("p1", text(0), index)).await
            }
            "PinItem" | "UnpinItem" | "UnlinkInstallation" => {
                self.status(method, &("p1", text(0))).await
            }
            "LinkInstallations" => self.status(method, &("p1", text(0), text(1))).await,
            other => panic!("no call {other}"),
        }
    }

    /// The profiles `HomeChanged` named since the last look. A signal is sent before its call's
    /// answer, so after an answer every one of them is here.
    async fn home_changed(&mut self) -> Vec<String> {
        let mut profiles = Vec::new();
        while let Some(Some(message)) = future::poll_once(self.messages.next()).await {
            let message = message.unwrap();
            if message
                .header()
                .member()
                .is_some_and(|m| m == "HomeChanged")
            {
                profiles.push(message.body().deserialize().unwrap());
            }
        }
        profiles
    }

    /// `GetHome` as a `home` step writes it.
    async fn home(&self, profile: &str) -> Json {
        type Record = std::collections::HashMap<String, OwnedValue>;
        let reply = self.reply("GetHome", &(profile,)).await;
        let (status, mut home): (String, Record) = reply.body().deserialize().unwrap();
        assert_eq!(status, "ok");
        let mut list = |key: &str| Vec::<String>::try_from(home.remove(key).unwrap()).unwrap();
        let (pinned, hidden) = (list("pinned"), list("hidden"));
        let rows: Vec<(String, bool)> = home.remove("rows").unwrap().try_into().unwrap();
        let rows: Vec<String> = rows
            .into_iter()
            .map(|(id, hidden)| format!("{}{id}", if hidden { "-" } else { "" }))
            .collect();
        serde_json::json!({ "rows": rows.join(","), "pinned": pinned, "hidden": hidden })
    }
}

#[test]
fn the_shared_cases_hold_over_d_bus() {
    let table: Json = serde_json::from_str(CASES).unwrap();
    let items: Vec<String> = serde_json::from_value(table["items"].clone()).unwrap();
    let cases = table["cases"].as_array().unwrap();
    assert!(!cases.is_empty());
    for case in cases {
        zbus::block_on(run(case, items.clone()));
    }
}

async fn run(case: &Json, items: Vec<String>) {
    let mut bus = Bus::new(items).await;
    let fresh = bus.home("p2").await;
    for (n, step) in case["steps"].as_array().unwrap().iter().enumerate() {
        let at = format!("{}, step {}: {step}", case["name"], n + 1);
        if let Some(method) = step["call"].as_str() {
            let status = bus.call(method, step["args"].as_array().unwrap()).await;
            assert_eq!(status, step["status"], "{at}");
            // An installation call changes the list, which ItemsChanged tells.
            let changed = step["changed"].as_bool().unwrap_or(false);
            let want: &[&str] = if changed { &["p1"] } else { &[] };
            assert_eq!(bus.home_changed().await, want, "HomeChanged, {at}");
        } else if let Some(gone) = step["gone"].as_str() {
            bus.items.retain(|i| i != gone);
            bus.read_sources().await;
        } else {
            assert_eq!(bus.home("p1").await, step["home"], "{at}");
        }
    }
    assert_eq!(bus.home("p2").await, fresh, "another profile's Home");
}
