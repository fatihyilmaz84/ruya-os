//! Which device made through `/dev/uhid` is a virtual pad of RuyaOS (06-input.md §3, RUY-2301,
//! RUY-2302): the one test, for `ruya-inputd`, which makes them, and `ruya-devices`, which must
//! show neither the pad nor its battery as a controller the player connected.
//!
//! All three must hold: it sits where the kernel puts uhid devices, on the **USB bus** (`bluetoothd`
//! makes uhid devices too, always on the Bluetooth bus), and its `HID_PHYS`, a line of its own in
//! the HID device's `uevent`, starts with `ruya-input/`. The name stands in the same file and may be
//! a remote device's own words, so a match anywhere in the file proves nothing. Only root and
//! `ruya-inputd` can make a uhid device on the USB bus; root's (a check's stand-in) has another phys.
//! The udev rules (`59-ruya-input-own.rules`, `69-ruya-input-origin.rules`) ask the same.

use std::fs;
use std::path::Path;

/// Where the kernel puts a HID device made through `/dev/uhid` on the USB bus
/// (`0003:054C:0CE6.0001`).
pub const UHID_USB: &str = "/devices/virtual/misc/uhid/0003:";

/// What the phys of every device `ruya-inputd` makes starts with (06 §1): the `HID_PHYS` of a uhid pad,
/// the `phys` of the others.
pub const OWN_PHYS: &str = "ruya-input/";

/// True for a device of ours: `devpath` is its sysfs path (or that of a device below it) without
/// `/sys`, `uevent` the text of the HID device's `uevent` file.
pub fn is_ours(devpath: &str, uevent: &str) -> bool {
    devpath.starts_with(UHID_USB)
        && value(uevent, "HID_PHYS").is_some_and(|phys| phys.starts_with(OWN_PHYS))
}

/// The value of `key` in a `uevent` file, where it is a line of its own.
fn value<'a>(uevent: &'a str, key: &str) -> Option<&'a str> {
    uevent
        .lines()
        .find_map(|l| l.strip_prefix(key)?.strip_prefix('='))
}

/// The HID device a devpath lies in or is, `None` when it was not made through `/dev/uhid` on the
/// USB bus.
fn hid_devpath(devpath: &str) -> Option<&str> {
    let rest = devpath.strip_prefix(UHID_USB)?;
    let end = rest.find('/').unwrap_or(rest.len());
    Some(&devpath[..UHID_USB.len() + end])
}

/// A HID device made through `/dev/uhid` on the USB bus: ours, or one that root made.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct UhidDevice {
    /// `/devices/virtual/misc/uhid/0003:054C:0CE6.0001`
    pub devpath: String,
    /// The text of its `uevent` file.
    pub uevent: String,
}

impl UhidDevice {
    /// The uhid device that a sysfs entry (a class link or a device, an input device or a power
    /// supply) belongs to. `None` for every other device, and for one that is gone.
    pub fn read(entry: &Path) -> Option<UhidDevice> {
        let real = fs::canonicalize(entry).ok()?;
        let real = real.to_str()?;
        let (sys, devpath) = real.split_at(real.find("/devices/")?);
        let hid = hid_devpath(devpath)?;
        Some(UhidDevice {
            devpath: hid.to_owned(),
            uevent: fs::read_to_string(format!("{sys}{hid}/uevent")).ok()?,
        })
    }

    pub fn is_ours(&self) -> bool {
        is_ours(&self.devpath, &self.uevent)
    }

    /// Its `HID_UNIQ`: a pad's address (`02:52:01:00:00:07`), "" when it has none.
    pub fn address(&self) -> &str {
        value(&self.uevent, "HID_UNIQ").unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HID: &str = "/devices/virtual/misc/uhid/0003:054C:0CE6.0001";

    fn uevent(name: &str, phys: &str) -> String {
        format!(
            "DRIVER=playstation\nHID_ID=0003:0000054C:00000CE6\nHID_NAME={name}\n\
             HID_PHYS={phys}\nHID_UNIQ=02:52:01:00:00:07\nMODALIAS=hid:b0003g0001v0000054Cp00000CE6\n"
        )
    }

    #[test]
    fn a_uhid_pad_with_our_phys_is_ours_at_every_path_below_it() {
        let ours = uevent("DualSense Wireless Controller", "ruya-input/pad1");
        for below in [
            "",
            "/input/input30/event20",
            "/power_supply/ps-controller-battery-02:52:01:00:00:07",
        ] {
            assert!(is_ours(&format!("{HID}{below}"), &ours), "{below}");
        }
    }

    #[test]
    fn a_stand_in_of_root_is_hardware() {
        assert!(!is_ours(HID, &uevent("Pad", "vm-check/uhid0")));
        assert!(!is_ours(HID, &uevent("Pad", "x/ruya-input/pad1")));
        assert!(!is_ours(HID, &uevent("Pad", "")));
        assert!(!is_ours(HID, ""));
    }

    #[test]
    fn a_name_that_spells_our_phys_proves_nothing() {
        assert!(!is_ours(
            HID,
            &uevent("HID_PHYS=ruya-input/x", "vm-check/uhid0")
        ));
        // bluetoothd's: a remote device can put a line break in its name, never choose the bus.
        let le = uevent("Pad\nHID_PHYS=ruya-input/x", "02:00:00:00:00:01");
        assert!(!is_ours(
            "/devices/virtual/misc/uhid/0005:045E:0B13.0002",
            &le
        ));
    }

    #[test]
    fn a_real_pad_with_our_phys_would_still_be_hardware() {
        let ours = uevent("Pad", "ruya-input/pad1");
        assert!(!is_ours(
            "/devices/pci0000:00/usb1/1-2/1-2:1.3/0003:054C:0CE6.0005",
            &ours
        ));
        assert!(!is_ours("/devices/virtual/input/input23/event17", &ours));
    }

    #[test]
    fn the_hid_device_of_a_path_is_found_and_only_there() {
        assert_eq!(
            hid_devpath(&format!("{HID}/input/input30/event20")),
            Some(HID)
        );
        assert_eq!(hid_devpath(HID), Some(HID));
        assert_eq!(hid_devpath("/devices/virtual/input/input30"), None);
        assert_eq!(
            hid_devpath("/devices/virtual/misc/uhid/0005:045E:0B13.0002/x"),
            None
        );
    }

    #[test]
    fn the_address_is_its_own_line() {
        let device = UhidDevice {
            devpath: HID.to_owned(),
            uevent: uevent("HID_UNIQ=aa:aa:aa:aa:aa:aa", "ruya-input/pad1"),
        };
        assert_eq!(device.address(), "02:52:01:00:00:07");
        assert_eq!(UhidDevice::default().address(), "");
    }

    /// The colons of a HID device's name are no Windows file name, and links need a privilege there.
    #[cfg(unix)]
    #[test]
    fn a_class_link_is_followed_to_the_hid_device() {
        let sys = std::env::temp_dir().join(format!("ruya-pads-uhid-{}", std::process::id()));
        let input = sys.join(&HID[1..]).join("input/input30");
        fs::create_dir_all(&input).expect("tree");
        fs::write(
            sys.join(&HID[1..]).join("uevent"),
            uevent("Pad", "ruya-input/pad1"),
        )
        .expect("uevent");
        let link = sys.join("link");
        std::os::unix::fs::symlink(&input, &link).expect("link");
        let device = UhidDevice::read(&link).expect("a uhid device");
        assert_eq!(device.devpath, HID);
        assert!(device.is_ours());
        assert_eq!(UhidDevice::read(&sys.join("gone")), None);
        fs::remove_dir_all(&sys).expect("clean");
    }
}
