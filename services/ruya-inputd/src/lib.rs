//! Ruya Input (06-input.md): reads every gamepad, turns it into navigation keys for the shell
//! (Phase 0, `mapping`) and, while an app has the focus, into virtual pads of the app's
//! profile (`routing`): Xbox 360-style ones (`pad`) or ones that match the player's own controller
//! (`matched`, `uhid`): a DualSense for a PlayStation pad (`dualsense`), a Switch Pro for a
//! Nintendo one (`switchpro`), with its motion and touch (`sensors`). The rules are pure and unit-tested on any host; evdev, uinput,
//! udev and the ACLs are behind `routing::Backend` (`linux`); `dbus` serves `org.ruyaos.Input1`.

pub mod accounts;
pub mod acl;
pub mod activity;
pub mod battery;
pub mod book;
pub mod caps;
pub mod dbus;
pub mod dualsense;
pub mod engine;
pub mod hid;
pub mod identity;
pub mod mapping;
pub mod marks;
pub mod matched;
pub mod nodes;
pub mod origin;
pub mod owners;
pub mod pad;
pub mod place;
pub mod profile;
pub mod routing;
pub mod seats;
pub mod sensors;
pub mod switchpro;
pub mod udev;
pub mod uhid;

#[cfg(target_os = "linux")]
pub mod linux;
