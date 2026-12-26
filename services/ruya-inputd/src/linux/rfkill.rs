//! The one rfkill call (linux/rfkill.h) of `ruya-radio-keys`: Wi-Fi and Bluetooth are switched in
//! Settings, so the kernel's own handling of radio keys is off (RUY-2328, 01-platform.md section 3).

use std::io;
use std::os::fd::{AsRawFd, BorrowedFd};

use super::sys::{check, ioc, NONE};

const RFKILL_IOCTL_NOINPUT: libc::c_ulong = ioc(NONE, b'R', 1, 0);
const _: () = assert!(RFKILL_IOCTL_NOINPUT == 0x5201);

/// Radio keys change nothing for as long as the open `/dev/rfkill` behind `rfkill` stays open, in
/// whichever process that is.
pub fn turn_radio_keys_off(rfkill: BorrowedFd) -> io::Result<()> {
    // SAFETY: the request takes no argument.
    check(unsafe { libc::ioctl(rfkill.as_raw_fd(), RFKILL_IOCTL_NOINPUT as _) }).map(|_| ())
}
