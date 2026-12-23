//! ruya-gamedata's use of the fd door (`ruya_fd_door`, ADR-048 A10): every fd the service hands
//! out is opened through its read-only view of the collection, `/run/ruya-gamedata/ro` (the unit's
//! `BindReadOnlyPaths=/var/lib/ruyaos/roms:/run/ruya-gamedata/ro`), by `ruya_fd_door::open::ViewOpener`,
//! and its peak of descriptors sizes the unit's limit.

/// The service's read-only view of the collection.
pub const VIEW_DIR: &str = "/run/ruya-gamedata/ro";

/// How many descriptors one fd handed out is in the process at its peak: the opened one, and the
/// copy zvariant's `add_fd` makes into the reply until it is sent.
pub const FD_COPIES: usize = 2;
/// The descriptors the process holds apart from those: the bus connections, the helpers' sockets,
/// the state files and an import's staged files.
pub const BASE_FDS: usize = 256;
/// `LimitNOFILE=` of `ruya-gamedata.service` (`tests/units.rs` checks the unit): every fd
/// Platform1's doors have in flight was opened here, so the peak is theirs (ADR-048 A33), with room
/// to spare.
pub const LIMIT_NOFILE: usize = 4096;
const _: () = assert!(FD_COPIES * ruya_ids::MAX_FDS_IN_FLIGHT + BASE_FDS <= LIMIT_NOFILE);

/// The bus adapter takes the door's fd only (RUY-1831).
#[cfg(test)]
mod bus_source {
    #[test]
    fn no_other_fd_reaches_the_bus() {
        ruya_fd_door::bus_source::assert_only_view_fds(include_str!("dbus.rs"));
    }
}
