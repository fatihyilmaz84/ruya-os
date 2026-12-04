//! ruya-gamedata: the console's one shared ROM collection (ADR-048, RUY-1153). The rules are pure
//! and tested on any host: the systems (`ruya-systems`, the data file `/usr/share/ruyaos/systems.toml`),
//! the layout of the collection (`layout.rs`), the index of its entries and its pages
//! (`index.rs`), the one rule that decides whether an fd may leave (`fdrule.rs`) and the calls
//! (`collection.rs`), and the mover that copies an import's staged sets in and writes the index
//! (`mover.rs`, RUY-1310), the ROM Manager's settings file (`settings.rs`, RUY-1366) and its
//! changes, Delete and FixMatch through the mover's plan and the one index writer (`manage.rs`,
//! RUY-1399), and the identification of the entries against each system's table, fetched through
//! the helper ruya-romfetch (`ident.rs`, its client `fetch.rs`; RUY-1418). The fd door itself, `ruya_fs::Dir::open_file_on_mount` and `fstat`
//! through the read-only view, is Linux only (`open.rs`); the D-Bus front end is `dbus.rs`.

pub mod collection;
pub mod dbus;
pub mod fdrule;
pub mod fetch;
pub mod ident;
pub mod index;
pub mod layout;
pub mod manage;
pub mod mover;
pub mod open;
pub mod settings;
pub mod status;
