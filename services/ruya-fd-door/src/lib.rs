//! The fd door (ADR-048 A10, amended by RUY-1826; a crate of its own since RUY-2213). Its one
//! promise: no fd leaves a service but one the fd rule passed. The rule is [`fdrule::may_leave`];
//! [`open`] opens a file below a service's read-only view and returns the only type a reply may
//! take, [`open::ViewFd`]; [`bus_source`] is the check a service's tests run over its D-Bus adapter.
//! The confined walk itself is ruya-fs's (`Dir::open_entry_on_mount`).

pub mod bus_source;
pub mod fdrule;
pub mod open;
