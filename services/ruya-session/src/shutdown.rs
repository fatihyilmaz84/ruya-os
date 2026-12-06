//! The system goes down: every app quits first (RUY-888).
//!
//! A profile's user manager (`user@<uid>.service`) cannot stop a frozen app ("Cannot stop frozen
//! unit") and kills it with SIGKILL when the system goes down, so a game frozen by the Hub or by a
//! profile switch lost what it saves at quit (the Dell, 2026-11-18). This service froze it, so it
//! thaws and stops it: logind's delay inhibitor lock holds the shutdown back until every app has
//! been stopped the way `Stop` does it. That happens after `PrepareForShutdown(true)` and before
//! logind queues the shutdown, while nothing has stopped yet; once the shutdown job is queued,
//! systemd refuses new jobs ("Transaction ... is destructive"), and every call this service makes
//! to a user manager (`systemctl --machine=<user>@.host`) starts a transient bridge unit.
//!
//! The lock is followed by `delay_lock::follow_delay_lock` (`delay_lock::SHUTDOWN`), the follower
//! the sleep lock uses too (ADR-051); `dbus::watch_shutdown` is logind's side.

use std::time::Duration;

use crate::session::STOP_GRACE;

/// How long the stop of every app may hold the shutdown back: the backstop's `STOP_GRACE`, then a
/// moment for the kill's end to be reported. A registered app's save wait (RUY-1099) is part of
/// its `STOP_GRACE` here (`Session::stop_all`), so it adds nothing. logind waits at most `InhibitDelayMaxSec`, which the
/// image sets longer (`image/rootfs/usr/lib/systemd/logind.conf.d/50-ruyaos-inhibit-delay.conf`).
pub const STOP_ALL_WAIT: Duration = Duration::from_secs(STOP_GRACE.as_secs() + 5);

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_wait_covers_the_backstop() {
        assert!(STOP_ALL_WAIT > STOP_GRACE);
    }
}
