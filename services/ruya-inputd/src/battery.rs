//! A pad's battery as its kernel power supply says it (06 §4.3): the one read of `capacity` and
//! `status` under the pad's HID device. The Linux side reads it when the pad connects, at every
//! `power_supply` uevent and every `READ_EVERY`; a driver need not send an event when the charge
//! moves. Reading may ask the pad itself (a HID battery), so never read under the router's lock.
//!
//! `ruya-devices` has its own numbers from UPower (the status cluster, Settings > Bluetooth), which
//! reads the same power supplies. The shell shows Devices1's number where it can tell which battery
//! is the pad's, and this one only where it cannot.

use std::path::Path;
use std::time::Duration;

use crate::caps::Part;

/// How often a battery is read again while a pad with a power supply is connected.
pub const READ_EVERY: Duration = Duration::from_secs(60);

/// What the power supply says.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Reading {
    /// Whether there is a power supply, and whether it reports a capacity.
    pub part: Part,
    /// 0..100, or -1 when there is none or it reports none.
    pub percent: i32,
    pub charging: bool,
}

impl Default for Reading {
    fn default() -> Self {
        Reading {
            part: Part::Missing,
            percent: -1,
            charging: false,
        }
    }
}

/// The battery of the pad whose HID device is at `device` (sysfs): the first of its
/// `power_supply` entries that reports a capacity.
pub fn read(device: Option<&Path>) -> Reading {
    let mut found = Reading::default();
    let Some(entries) = device.and_then(|d| std::fs::read_dir(d.join("power_supply")).ok()) else {
        return found;
    };
    for entry in entries.flatten() {
        found.part = Part::Present;
        let text = |file| std::fs::read_to_string(entry.path().join(file)).unwrap_or_default();
        if let Ok(capacity) = text("capacity").trim().parse::<u8>() {
            return Reading {
                part: Part::Usable,
                percent: i32::from(capacity.min(100)),
                charging: text("status").trim() == "Charging",
            };
        }
    }
    found
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    /// A HID device folder of this test's own with one power supply holding `files`.
    fn device(name: &str, files: &[(&str, &str)]) -> PathBuf {
        let dir =
            std::env::temp_dir().join(format!("ruya-inputd-battery-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let supply = dir.join("power_supply").join("ps-controller-battery-test");
        std::fs::create_dir_all(&supply).expect("the folder");
        for (file, text) in files {
            std::fs::write(supply.join(file), text).expect("the file");
        }
        dir
    }

    #[test]
    fn capacity_and_status_are_read_as_the_kernel_writes_them() {
        let charging = device(
            "charging",
            &[("capacity", "65\n"), ("status", "Charging\n")],
        );
        assert_eq!(
            read(Some(&charging)),
            Reading {
                part: Part::Usable,
                percent: 65,
                charging: true
            }
        );
        let on_battery = device("full", &[("capacity", "100\n"), ("status", "Full\n")]);
        assert_eq!(read(Some(&on_battery)).percent, 100);
        assert!(!read(Some(&on_battery)).charging);
    }

    #[test]
    fn a_supply_without_a_capacity_is_there_and_gives_no_number() {
        let level_only = device("level", &[("capacity_level", "Normal\n")]);
        assert_eq!(
            read(Some(&level_only)),
            Reading {
                part: Part::Present,
                percent: -1,
                charging: false
            }
        );
    }

    #[test]
    fn no_supply_is_missing() {
        assert_eq!(read(None), Reading::default());
        assert_eq!(read(Some(Path::new("/nowhere/at/all"))), Reading::default());
    }
}
