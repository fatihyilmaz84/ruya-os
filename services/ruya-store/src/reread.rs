//! When the remotes are read again without anybody asking: once a day, soon after a read that
//! failed (or found that an app's permissions cannot be read), and when the network comes after it. Pure rules: the time is passed in,
//! `follow::keep_catalogue` waits and reads.

/// A good read holds this long; also the time between the tries once the retries are used up.
pub const DAY: i64 = 24 * 60 * 60;
/// How long after each failed read in a row the next try comes; then once a [`DAY`].
pub const RETRIES: [i64; 3] = [60, 5 * 60, 30 * 60];

#[derive(Debug, Default)]
pub struct Rereads {
    /// Unix seconds at which the last read began; `None`: the service has not read yet.
    last: Option<i64>,
    /// How many reads in a row failed.
    failures: usize,
    /// The network came since the last read began.
    connected: bool,
}

impl Rereads {
    /// The console is connected (Devices1.Network `Connected`).
    pub fn connected(&mut self) {
        self.connected = true;
    }

    /// A read begins. A network that comes while it runs counts for the next one.
    pub fn began(&mut self, now: i64) {
        self.last = Some(now);
        self.connected = false;
    }

    /// What an app asks for could not be read, though the last read of the remotes was good: they are
    /// away now, as after a read that failed now. Nothing more after a failed read: it is tried again
    /// already.
    pub fn unread(&mut self, now: i64) {
        if self.last.is_some() && self.failures == 0 {
            self.began(now);
            self.ended(false);
        }
    }

    pub fn ended(&mut self, good: bool) {
        self.failures = if good { 0 } else { self.failures + 1 };
    }

    /// Seconds until the next read, 0 for now. After one failed read the network that comes starts it
    /// at once (the console that booted before its network); after more of them at most once a minute,
    /// so a network that comes and goes makes no storm. After a good read it changes nothing.
    pub fn wait(&self, now: i64) -> i64 {
        let Some(last) = self.last else { return 0 };
        let by_itself = match self.failures {
            0 => DAY,
            n => RETRIES.get(n - 1).copied().unwrap_or(DAY),
        };
        let after = match (self.connected, self.failures) {
            (true, 1) => 0,
            (true, 2..) => RETRIES[0],
            _ => by_itself,
        };
        // A clock that was set back does not hold the read off.
        if last > now {
            return 0;
        }
        (last + after - now).max(0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const T: i64 = 1_800_000_000;

    fn after(reads: &[bool], connected: bool) -> Rereads {
        let mut r = Rereads::default();
        for good in reads {
            r.began(T);
            r.ended(*good);
        }
        if connected {
            r.connected();
        }
        r
    }

    #[test]
    fn a_good_read_holds_a_day_whatever_the_network_does() {
        assert_eq!(Rereads::default().wait(T), 0, "the first read is due");
        assert_eq!(after(&[true], false).wait(T + 10), DAY - 10);
        assert_eq!(after(&[true], true).wait(T + 10), DAY - 10);
        assert_eq!(after(&[true], false).wait(T + DAY + 5), 0);
        assert_eq!(after(&[false, true], true).wait(T), DAY);
    }

    #[test]
    fn a_failed_read_is_tried_three_times_and_then_once_a_day() {
        let waits: Vec<i64> = (1..=5)
            .map(|n| after(&vec![false; n], false).wait(T))
            .collect();
        assert_eq!(waits, [60, 300, 1800, DAY, DAY]);
    }

    #[test]
    fn the_network_starts_the_first_retry_at_once_and_the_later_ones_a_minute_apart() {
        assert_eq!(after(&[false], true).wait(T), 0);
        assert_eq!(after(&[false; 2], true).wait(T), 60);
        assert_eq!(after(&[false; 9], true).wait(T + 20), 40);
    }

    #[test]
    fn a_network_that_comes_while_a_read_runs_counts_for_the_next_one() {
        let mut r = after(&[], true);
        r.began(T);
        r.ended(false);
        assert_eq!(r.wait(T), 60, "it was there before this read");
        let mut r = Rereads::default();
        r.began(T);
        r.connected();
        r.ended(false);
        assert_eq!(r.wait(T), 0);
    }

    #[test]
    fn permissions_nobody_could_read_count_as_a_failed_read() {
        let mut r = after(&[true], true);
        r.unread(T + 500);
        assert_eq!(r.wait(T + 500), 60, "not at once: the remotes are away");
        r.connected();
        assert_eq!(r.wait(T + 501), 0, "the network that comes starts it");
        let mut r = after(&[false; 3], false);
        r.unread(T + 500);
        assert_eq!(r.wait(T + 500), 1300, "its tries are planned already");
        let mut r = Rereads::default();
        r.unread(T);
        assert_eq!(r.wait(T), 0, "the first read is due anyway");
    }

    #[test]
    fn a_clock_that_was_set_back_does_not_hold_the_read_off() {
        assert_eq!(after(&[true], false).wait(T - 5), 0);
    }
}
