//! org.ruyaos.GameData1 on D-Bus. Thin adapter: the rules live in `collection.rs`, `index.rs`,
//! `layout.rs`, `fdrule.rs` and `mover.rs`; this file converts the filter, the records and the id
//! lists, and sends `EntriesChanged`.

use std::collections::HashMap;
use std::sync::{Arc, RwLockReadGuard};

use zbus::interface;
use zbus::object_server::SignalEmitter;
use zbus::zvariant::{OwnedValue, Value};

use crate::collection::{Collection, Shared};
use crate::index::{Entry, Filter};
use crate::open::ViewOpener;
use crate::status::Status;

pub const BUS_NAME: &str = "org.ruyaos.GameData1";
pub const OBJECT_PATH: &str = "/org/ruyaos/GameData1";

pub type Dict = HashMap<String, OwnedValue>;

pub struct GameDataIface {
    /// Shared with the mover's thread (`shared`): every call reads under one read lock, so a page
    /// never sees half of the mover's index swap.
    collection: Arc<Shared>,
    /// OpenEntry's (Linux only, above).
    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    opener: ViewOpener,
}

impl GameDataIface {
    pub fn new(collection: Collection, opener: ViewOpener) -> Self {
        GameDataIface {
            collection: Arc::new(Shared::new(collection)),
            opener,
        }
    }

    /// The collection, for the mover (`mover::import` on its own thread).
    pub fn shared(&self) -> Arc<Shared> {
        Arc::clone(&self.collection)
    }

    fn read(&self) -> Result<RwLockReadGuard<'_, Collection>, Status> {
        self.collection.read()
    }

    /// `EntriesChanged` for what a job or a delete changed (each set's id once; `changed` is
    /// empty in v1). Nothing is sent when all three are empty.
    pub async fn announce(
        emitter: &SignalEmitter<'_>,
        added: &[String],
        removed: &[String],
        changed: &[String],
    ) {
        if added.is_empty() && removed.is_empty() && changed.is_empty() {
            return;
        }
        if let Err(e) = Self::entries_changed(emitter, added, removed, changed).await {
            eprintln!("ruya-gamedata: EntriesChanged not sent: {e}");
        }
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

    fn entries_reply(
        &self,
        filter: &HashMap<String, OwnedValue>,
        offset: u32,
        limit: u32,
    ) -> (String, Vec<Dict>) {
        let page = filter_of(filter).and_then(|f| {
            let c = self.read()?;
            let page = c.entries(&f, offset, limit)?;
            Ok(page.into_iter().map(entry_record).collect())
        });
        match page {
            Ok(records) => (Status::Ok.as_str().to_owned(), records),
            Err(status) => (status.as_str().to_owned(), Vec::new()),
        }
    }
}

/// The `Entry` record `ListEntries` serves (public for the contract test).
pub fn entry_record(e: &Entry) -> Dict {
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
        ("members", Value::from(members)),
        ("available", Value::from(true)),
    ];
    if let Some(region) = &e.region {
        entries.push(("region", Value::from(region.clone())));
    }
    entries
        .into_iter()
        .filter_map(|(k, v)| OwnedValue::try_from(v).ok().map(|v| (k.to_owned(), v)))
        .collect()
}

/// The filter of `ListEntries` from its `a{sv}`: the keys `system` (s), `sha1s` and `ids` (as);
/// another key or another type is `InvalidArgument`, and so is a value `Filter::new` refuses.
pub fn filter_of(dict: &HashMap<String, OwnedValue>) -> Result<Filter, Status> {
    let (mut system, mut sha1s, mut ids) = (None, None, None);
    for (key, value) in dict {
        let value: &Value = value;
        match key.as_str() {
            "system" => {
                let id = <&str>::try_from(value).map_err(|_| Status::InvalidArgument)?;
                system = Some(id.to_owned());
            }
            "sha1s" => sha1s = Some(strings(value)?),
            "ids" => ids = Some(strings(value)?),
            _ => return Err(Status::InvalidArgument),
        }
    }
    Filter::new(system, sha1s, ids)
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
/// bus, the Windows tests) serves ListSystems and ListEntries only; the contract test lists
/// OpenEntry as not built there. One macro holds the shared methods, so both builds serve the same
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

            /// The collection changed (`announce`): an import added sets, later a delete removed
            /// some; `changed` is empty in v1.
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
                    .map(|(name, fd)| (name, zbus::zvariant::OwnedFd::from(fd)))
                    .collect(),
            ),
            Err(status) => (status.as_str().to_owned(), Vec::new()),
        }
    }
}

#[cfg(not(target_os = "linux"))]
gamedata_interface! {}
