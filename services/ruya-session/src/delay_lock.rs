//! logind's delay inhibitor locks: the one follower both of this service's locks use (ADR-051
//! point 1). The shutdown lock (RUY-888, `shutdown.rs`) lets every app quit before the system goes
//! down; the sleep lock (ADR-051) lets every app be frozen before the system sleeps. The order is
//! here, with the OS behind closures (`follow_delay_lock`); `dbus::watch_delay_lock` is logind's
//! side.

use std::future::Future;

use futures_lite::{Stream, StreamExt};

/// Who holds the locks, as `systemd-inhibit --list` shows it.
pub const INHIBIT_WHO: &str = "RuyaOS session";

/// One of logind's delay locks: what it inhibits (`Inhibit`'s `what`), the `Prepare...` signal
/// that starts and ends it, and why (shown by `systemd-inhibit --list`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DelayLock {
    pub what: &'static str,
    pub signal: &'static str,
    pub why: &'static str,
}

/// Every app quits (and can save) before the system goes down (RUY-888).
pub const SHUTDOWN: DelayLock = DelayLock {
    what: "shutdown",
    signal: "PrepareForShutdown",
    why: "Every app is stopped (and can save) before the system goes down",
};

/// Every app is frozen before the system sleeps (ADR-051).
pub const SLEEP: DelayLock = DelayLock {
    what: "sleep",
    signal: "PrepareForSleep",
    why: "Every app is frozen before the system sleeps",
};

/// Holds a delay lock (`take`: `None` when logind refused it) and follows its `Prepare...` values
/// (`signals`). At `true`, `started` runs (it returns when its work is done or its bound has
/// passed), and only then the lock is dropped, which lets logind go on. At `false` (a shutdown
/// called off, the wake after a sleep) `ended` runs and a new lock is taken, so the next one is
/// held back too. Returns when `signals` ends.
pub async fn follow_delay_lock<L, T, TF, Sig, S, SF, E>(take: T, signals: Sig, started: S, ended: E)
where
    T: Fn() -> TF,
    TF: Future<Output = Option<L>>,
    Sig: Stream<Item = bool>,
    S: Fn() -> SF,
    SF: Future<Output = ()>,
    E: Fn(),
{
    let mut signals = std::pin::pin!(signals);
    let mut lock = take().await;
    while let Some(start) = signals.next().await {
        if start {
            started().await;
            // Closing the lock's file descriptor tells logind to go on.
            drop(lock.take());
        } else {
            ended();
            if lock.is_none() {
                lock = take().await;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;

    /// A lock that writes "release N" into the log when it is dropped.
    struct Lock<'a> {
        n: usize,
        log: &'a RefCell<Vec<String>>,
    }

    impl Drop for Lock<'_> {
        fn drop(&mut self) {
            self.log.borrow_mut().push(format!("release {}", self.n));
        }
    }

    /// Runs `follow_delay_lock` over `values`; `grant` says whether each `take` gets a lock.
    fn run(values: &[bool], grant: bool) -> Vec<String> {
        let log = RefCell::new(Vec::new());
        let taken = RefCell::new(0);
        let take = || async {
            *taken.borrow_mut() += 1;
            let n = *taken.borrow();
            log.borrow_mut().push(format!("take {n}"));
            grant.then(|| Lock { n, log: &log })
        };
        let started = || async {
            log.borrow_mut().push("work begins".to_owned());
            // The work takes its time (apps quit, freezes): the lock must still be held meanwhile.
            futures_lite::future::yield_now().await;
            log.borrow_mut().push("work done".to_owned());
        };
        let ended = || log.borrow_mut().push("ended".to_owned());
        let signals = futures_lite::stream::iter(values.to_vec());
        futures_lite::future::block_on(follow_delay_lock(take, signals, started, ended));
        log.into_inner()
    }

    #[test]
    fn the_lock_is_released_only_after_the_work_is_done() {
        assert_eq!(
            run(&[true], true),
            ["take 1", "work begins", "work done", "release 1"]
        );
    }

    #[test]
    fn the_end_runs_its_step_and_takes_a_new_lock_for_the_next_one() {
        assert_eq!(
            run(&[true, false, true], true),
            [
                "take 1",
                "work begins",
                "work done",
                "release 1",
                "ended",
                "take 2",
                "work begins",
                "work done",
                "release 2",
            ]
        );
    }

    #[test]
    fn a_false_while_the_lock_is_held_takes_no_second_lock() {
        assert_eq!(run(&[false], true), ["take 1", "ended", "release 1"]);
    }

    #[test]
    fn without_a_lock_the_work_is_still_done() {
        // logind refused the lock: it will not wait, but the work is done anyway.
        assert_eq!(run(&[true], false), ["take 1", "work begins", "work done"]);
    }
}
