//! The one pacing of a service's `JobChanged` (ADR-048 A12.2 point 5; moved here from
//! ruya-platform's manager door, RUY-1384): a job's change goes out at once when none of that job
//! went out in the last [`JOB_INTERVAL`], else the latest one is held until the interval is over
//! ([`Pacer::due`], at [`Pacer::next_due`]); a job's final state always goes out at once, drops
//! what was held of it and ends its pacing. So at most two changes a second per job, each the
//! latest, and the final state is never lost. Pure: the caller passes the time and sends what it
//! is given (ruya-gamedata's announcer thread, ruya-platform's `roms_manage::JobPacer`).

use std::collections::BTreeMap;
use std::time::{Duration, Instant};

/// At most two changes a second per job.
pub const JOB_INTERVAL: Duration = Duration::from_millis(500);

/// One job's pacing: when it last went out and the latest change held back since.
#[derive(Debug)]
struct Paced<R> {
    last: Instant,
    held: Option<R>,
}

/// The pacing of every job a service announces, by its key (the job id).
#[derive(Debug)]
pub struct Pacer<K, R> {
    jobs: BTreeMap<K, Paced<R>>,
}

impl<K, R> Default for Pacer<K, R> {
    fn default() -> Self {
        Pacer {
            jobs: BTreeMap::new(),
        }
    }
}

impl<K: Ord, R> Pacer<K, R> {
    /// A change of job `key` (`last`: its final state): `Some` to send now, `None` held back.
    pub fn offer(&mut self, key: K, change: R, last: bool, now: Instant) -> Option<R> {
        if last {
            self.jobs.remove(&key);
            return Some(change);
        }
        match self.jobs.get_mut(&key) {
            Some(paced) if now < paced.last + JOB_INTERVAL => {
                paced.held = Some(change);
                None
            }
            _ => {
                self.jobs.insert(
                    key,
                    Paced {
                        last: now,
                        held: None,
                    },
                );
                Some(change)
            }
        }
    }

    /// The held changes whose interval is over at `now`, to send now; a job with nothing held
    /// whose interval is over is forgotten (its next change goes out at once anyway).
    pub fn due(&mut self, now: Instant) -> Vec<R> {
        let mut out = Vec::new();
        self.jobs.retain(|_, paced| {
            if now < paced.last + JOB_INTERVAL {
                return true;
            }
            match paced.held.take() {
                Some(change) => {
                    out.push(change);
                    paced.last = now;
                    true
                }
                None => false,
            }
        });
        out
    }

    /// When the next held change is due, for the caller's timer.
    pub fn next_due(&self) -> Option<Instant> {
        self.jobs
            .values()
            .filter(|paced| paced.held.is_some())
            .map(|paced| paced.last + JOB_INTERVAL)
            .min()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// At most two changes a second per job, the latest one sent once the interval is over, and
    /// the final state at once (A12.2 point 5). Moved from ruya-platform's
    /// `job_changes_are_paced_and_the_final_state_always_goes_out` (RUY-1384); the kind filter
    /// stayed in the door with its test.
    #[test]
    fn job_changes_are_paced_and_the_final_state_always_goes_out() {
        let now = Instant::now();
        let ms = |n: u64| now + Duration::from_millis(n);
        let mut p: Pacer<&str, &str> = Pacer::default();
        assert_eq!(p.offer("j", "queued", false, ms(0)), Some("queued"));
        assert_eq!(p.offer("j", "running", false, ms(100)), None, "held");
        assert_eq!(
            p.offer("j", "paused", false, ms(200)),
            None,
            "the latest held"
        );
        assert_eq!(
            p.offer("k", "running", false, ms(200)),
            Some("running"),
            "another job is paced on its own"
        );
        assert_eq!(p.next_due(), Some(ms(500)));
        assert!(p.due(ms(499)).is_empty());
        assert_eq!(p.due(ms(500)), ["paused"]);
        assert_eq!(p.offer("j", "running", false, ms(600)), None);
        assert_eq!(
            p.offer("j", "finished", true, ms(700)),
            Some("finished"),
            "the final state at once"
        );
        assert!(p.due(ms(5000)).is_empty(), "and nothing held of it after");
        assert_eq!(p.next_due(), None);
    }

    /// A job whose interval is over with nothing held is forgotten: its next change goes out at
    /// once.
    #[test]
    fn a_quiet_job_sends_its_next_change_at_once() {
        let now = Instant::now();
        let ms = |n: u64| now + Duration::from_millis(n);
        let mut p: Pacer<&str, u32> = Pacer::default();
        assert_eq!(p.offer("j", 1, false, ms(0)), Some(1));
        assert!(p.due(ms(600)).is_empty());
        assert_eq!(p.next_due(), None);
        assert_eq!(p.offer("j", 2, false, ms(601)), Some(2));
    }
}
