//! ruya-platform: the one door for sandboxed apps (`org.ruyaos.Platform1`, ADR-022 tier B).
//! Everything here but the adapters (`dbus.rs`, `follow.rs`, `input1.rs`, `library1.rs`, `players_dbus.rs`, `roms_dbus.rs`, `roms_manage_dbus.rs`,
//! `saves_manage_dbus.rs`) and the
//! Linux readers in `procfs.rs` is pure and tested on any host: who the caller is (`identity`), what the player allowed or denied (`store`, and the key
//! families in `capabilities`), whether that is for the build that asks (`builds`), what an instance holds only this time (`grants`), the
//! rate and size limits (`limits`), the gate every call passes (`door`), where capabilities plug
//! in (`registry`), the first capability (`lifecycle`), who is seated (`players`), the ROM door (`roms`), the gate of the manager
//! doors (`manager`), the ROM Manager's (`roms_manage`) and the Saves app's (`saves_manage`, over `saves`); records passed on are rebuilt
//! in `record`. `mock` is the developer mock's scenario
//! world and control interface (RUY-158: the `ruya-platform-mock` binary; only with the `dev-mock` feature, never in the image).

pub mod builds;
pub mod capabilities;
pub mod dbus;
pub mod door;
mod follow;
pub mod gamedata;
pub mod grants;
pub mod held;
pub mod identity;
pub mod input1;
pub mod library1;
pub mod lifecycle;
pub mod limits;
pub mod manager;
#[cfg(feature = "dev-mock")]
pub mod mock;
pub mod players;
pub mod players_dbus;
pub mod procfs;
pub mod record;
pub mod registry;
pub mod roms;
pub mod roms_dbus;
pub mod roms_manage;
pub mod roms_manage_dbus;
pub mod saves;
pub mod saves_manage;
pub mod saves_manage_dbus;
pub mod status;
pub mod store;

pub use door::Platform;
pub use status::Status;
