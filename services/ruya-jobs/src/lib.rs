//! The numbers of ADR-026's download job record, shared by every service that owns download jobs
//! (`ruya-store` now, `ruya-update` with RUY-29): the smoothed rate (`rate_bps`), the time left
//! (`eta_s`) and the per-day stats ledger behind `GetDownloadStats`. Pure: time is passed in, the
//! ledger is text in and out; each service keeps its own file.

use std::time::{Duration, Instant};

use ruya_days::{format_day, parse_day};

/// Byte counts are turned into a rate at most this often.
pub const SAMPLE: Duration = Duration::from_secs(1);
/// The time constant of the exponential smoothing, in seconds.
pub const TIME_CONSTANT_SECS: f64 = 5.0;
/// With no new byte for this long the rate is 0 (unknown), whatever it was.
pub const STALL: Duration = Duration::from_secs(10);

/// The smoothed download rate of one run of a job: byte counts sampled at most once a second,
/// exponential smoothing with a 5 s time constant, 0 after 10 s without a byte. A new run (a
/// resume) starts a new `Rate`.
#[derive(Debug, Clone, Default)]
pub struct Rate {
    /// The last sample taken: when, and the byte count then.
    last: Option<(Instant, u64)>,
    /// When the byte count last grew (or the first sample, before any byte).
    last_byte: Option<Instant>,
    smoothed: f64,
    /// A first rate has been measured: the smoothing starts from it, not from 0.
    primed: bool,
}

impl Rate {
    /// Records the byte count `bytes` (all bytes of this run so far) at `now` and answers the rate
    /// in bytes per second. Samples less than `SAMPLE` apart only read the rate.
    pub fn sample(&mut self, now: Instant, bytes: u64) -> u64 {
        let Some((at, before)) = self.last else {
            self.last = Some((now, bytes));
            self.last_byte = Some(now);
            return 0;
        };
        let dt = now.saturating_duration_since(at);
        if dt < SAMPLE {
            return self.bps(now);
        }
        let delta = bytes.saturating_sub(before);
        let instant = delta as f64 / dt.as_secs_f64();
        if delta > 0 {
            self.last_byte = Some(now);
        }
        if self.stalled(now) {
            self.smoothed = 0.0;
            self.primed = false;
        } else if !self.primed {
            if delta > 0 {
                self.smoothed = instant;
                self.primed = true;
            }
        } else {
            let alpha = 1.0 - (-dt.as_secs_f64() / TIME_CONSTANT_SECS).exp();
            self.smoothed += alpha * (instant - self.smoothed);
        }
        self.last = Some((now, bytes));
        self.bps(now)
    }

    /// The rate at `now` without a new sample: 0 once no byte came for `STALL`.
    pub fn bps(&self, now: Instant) -> u64 {
        if self.stalled(now) || !self.primed {
            0
        } else {
            self.smoothed.max(0.0).round() as u64
        }
    }

    fn stalled(&self, now: Instant) -> bool {
        self.last_byte
            .is_some_and(|t| now.saturating_duration_since(t) >= STALL)
    }
}

/// Seconds left: `total * (100 - percent) / 100 / rate`, rounded up; 0 (unknown) when the total
/// or the rate is 0 (a total of 0 leaves nothing to count down).
pub fn eta_s(total: u64, percent: u32, rate_bps: u64) -> u32 {
    if rate_bps == 0 {
        return 0;
    }
    let left = u128::from(total) * u128::from(100 - percent.min(100));
    let per_second = 100 * u128::from(rate_bps);
    u32::try_from(left.div_ceil(per_second)).unwrap_or(u32::MAX)
}

/// Days the ledger keeps, and the most `recent` answers.
pub const KEEP_DAYS: i32 = 90;

/// One local day of the ledger.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DayStats {
    /// Local day number (`ruya_days::day_of`).
    pub day: i32,
    /// Bytes fetched that day.
    pub bytes: u64,
    /// Jobs that finished that day, whatever their status.
    pub jobs: u32,
    /// Of those, the ones that failed (any status but "ok" and "cancelled").
    pub failed: u32,
}

const HEADER: &str = "ruya-download-stats 1";

/// The per-day totals of one service (`GetDownloadStats`): at most `KEEP_DAYS` days, the oldest
/// dropped first.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Ledger {
    /// Sorted by day, oldest first; one entry per day.
    days: Vec<DayStats>,
}

impl Ledger {
    fn entry(&mut self, day: i32) -> &mut DayStats {
        let at = match self.days.binary_search_by_key(&day, |d| d.day) {
            Ok(at) => at,
            Err(at) => {
                self.days.insert(
                    at,
                    DayStats {
                        day,
                        ..DayStats::default()
                    },
                );
                at
            }
        };
        &mut self.days[at]
    }

    /// Bytes fetched on `day`. Returns whether anything changed.
    pub fn add_bytes(&mut self, day: i32, bytes: u64) -> bool {
        if bytes == 0 {
            return false;
        }
        let e = self.entry(day);
        e.bytes = e.bytes.saturating_add(bytes);
        self.cap();
        true
    }

    /// A job finished on `day`.
    pub fn add_finished(&mut self, day: i32, failed: bool) {
        let e = self.entry(day);
        e.jobs = e.jobs.saturating_add(1);
        if failed {
            e.failed = e.failed.saturating_add(1);
        }
        self.cap();
    }

    /// Drops the days older than `KEEP_DAYS` before `today`.
    pub fn prune(&mut self, today: i32) {
        self.days.retain(|d| d.day > today - KEEP_DAYS);
    }

    /// At most `KEEP_DAYS` entries, the newest (a clock that jumped cannot grow the file).
    fn cap(&mut self) {
        let over = self.days.len().saturating_sub(KEEP_DAYS as usize);
        self.days.drain(..over);
    }

    /// The days of the last `days` (1..=90) up to `today` that have bytes, newest first; `None`
    /// for a `days` outside 1..=90.
    pub fn recent(&self, today: i32, days: u32) -> Option<Vec<DayStats>> {
        if !(1..=KEEP_DAYS as u32).contains(&days) {
            return None;
        }
        let from = today - days as i32;
        Some(
            self.days
                .iter()
                .rev()
                .filter(|d| d.day > from && d.day <= today && d.bytes > 0)
                .copied()
                .collect(),
        )
    }

    /// The file's text: a header, then one tab-separated line per day.
    pub fn encode(&self) -> String {
        let mut text = format!("{HEADER}\n");
        for d in &self.days {
            text.push_str(&format!(
                "day\t{}\t{}\t{}\t{}\n",
                format_day(d.day),
                d.bytes,
                d.jobs,
                d.failed
            ));
        }
        text
    }

    /// A file written by `encode`, read as untrusted input: a line that does not parse and a
    /// second line of the same day are dropped; nothing for a file that is not one.
    pub fn decode(text: &str) -> Ledger {
        let mut lines = text.lines();
        if lines.next() != Some(HEADER) {
            return Ledger::default();
        }
        let mut ledger = Ledger::default();
        for line in lines {
            let f: Vec<&str> = line.split('\t').collect();
            let ["day", day, bytes, jobs, failed] = f.as_slice() else {
                continue;
            };
            let (Some(day), Ok(bytes), Ok(jobs), Ok(failed)) = (
                parse_day(day),
                bytes.parse::<u64>(),
                jobs.parse::<u32>(),
                failed.parse::<u32>(),
            ) else {
                continue;
            };
            if ledger.days.iter().any(|d| d.day == day) {
                continue;
            }
            *ledger.entry(day) = DayStats {
                day,
                bytes,
                jobs,
                failed: failed.min(jobs),
            };
        }
        ledger.cap();
        ledger
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(start: Instant, secs: f64) -> Instant {
        start + Duration::from_secs_f64(secs)
    }

    #[test]
    fn a_steady_download_reads_its_rate() {
        let t0 = Instant::now();
        let mut r = Rate::default();
        assert_eq!(r.sample(t0, 0), 0, "no rate before a second sample");
        assert_eq!(
            r.sample(at(t0, 1.0), 1_000_000),
            1_000_000,
            "the first rate as it is"
        );
        for s in 2..10 {
            assert_eq!(r.sample(at(t0, s as f64), s * 1_000_000), 1_000_000);
        }
    }

    #[test]
    fn samples_closer_than_a_second_only_read() {
        let t0 = Instant::now();
        let mut r = Rate::default();
        r.sample(t0, 0);
        r.sample(at(t0, 1.0), 1000);
        assert_eq!(
            r.sample(at(t0, 1.5), 900_000),
            1000,
            "half a second later: not sampled"
        );
        // The bytes of the skipped call count at the next sample.
        assert!(r.sample(at(t0, 2.0), 1_001_000) > 1000);
    }

    #[test]
    fn a_change_of_speed_is_smoothed_with_a_five_second_constant() {
        let t0 = Instant::now();
        let mut r = Rate::default();
        r.sample(t0, 0);
        r.sample(at(t0, 1.0), 1_000_000);
        // From 1 MB/s to 2 MB/s: after one second the rate moved 1 - e^(-1/5) = 18 % of the way.
        let one = r.sample(at(t0, 2.0), 3_000_000);
        assert_eq!(one, 1_181_269);
        // After five more seconds at 2 MB/s it is 1 - e^(-6/5) = 70 % of the way.
        let mut bytes = 3_000_000;
        let mut rate = one;
        for s in 3..=7 {
            bytes += 2_000_000;
            rate = r.sample(at(t0, s as f64), bytes);
        }
        assert_eq!(rate, 1_698_806);
    }

    #[test]
    fn ten_seconds_without_a_byte_is_zero() {
        let t0 = Instant::now();
        let mut r = Rate::default();
        r.sample(t0, 0);
        r.sample(at(t0, 1.0), 500_000);
        for s in 2..=10 {
            assert!(
                r.sample(at(t0, s as f64), 500_000) > 0,
                "{s} s: still decaying"
            );
        }
        assert_eq!(
            r.sample(at(t0, 11.0), 500_000),
            0,
            "10 s after the last byte"
        );
        assert_eq!(r.bps(at(t0, 30.0)), 0);
        // Bytes again: the rate starts from what is measured, not from the old value.
        assert_eq!(
            r.sample(at(t0, 31.0), 500_000),
            0,
            "the stall ends with a byte"
        );
        assert_eq!(r.sample(at(t0, 32.0), 800_000), 300_000);
    }

    #[test]
    fn a_run_that_never_fetches_has_no_rate() {
        let t0 = Instant::now();
        let mut r = Rate::default();
        for s in 0..20 {
            assert_eq!(r.sample(at(t0, s as f64), 0), 0);
        }
    }

    #[test]
    fn eta_is_unknown_without_a_total_or_a_rate() {
        assert_eq!(eta_s(0, 10, 1_000_000), 0, "no total");
        assert_eq!(eta_s(100_000_000, 10, 0), 0, "no rate");
        assert_eq!(eta_s(100_000_000, 50, 1_000_000), 50);
        assert_eq!(eta_s(100_000_000, 50, 3_000_000), 17, "rounded up");
        assert_eq!(eta_s(100_000_000, 100, 1_000_000), 0, "done");
        assert_eq!(
            eta_s(100_000_000, 250, 1_000_000),
            0,
            "a percent above 100 is 100"
        );
        assert_eq!(eta_s(u64::MAX, 0, 1), u32::MAX, "never wraps");
    }

    #[test]
    fn the_ledger_adds_up_per_day() {
        let mut l = Ledger::default();
        assert!(!l.add_bytes(20_000, 0), "nothing to add");
        assert!(l.add_bytes(20_000, 100));
        l.add_bytes(20_000, 50);
        l.add_finished(20_000, false);
        l.add_finished(20_000, true);
        l.add_bytes(20_002, 7);
        l.add_finished(20_001, true); // a day with a failure and no bytes
        let recent = l.recent(20_002, 90).unwrap();
        assert_eq!(
            recent,
            [
                DayStats {
                    day: 20_002,
                    bytes: 7,
                    jobs: 0,
                    failed: 0
                },
                DayStats {
                    day: 20_000,
                    bytes: 150,
                    jobs: 2,
                    failed: 1
                },
            ],
            "newest first, the day without bytes left out"
        );
        assert_eq!(l.recent(20_002, 1).unwrap().len(), 1, "today only");
        assert_eq!(
            l.recent(20_002, 2).unwrap().len(),
            1,
            "yesterday had no bytes"
        );
        assert_eq!(l.recent(20_002, 3).unwrap().len(), 2);
        assert!(l.recent(20_002, 0).is_none());
        assert!(l.recent(20_002, 91).is_none());
    }

    #[test]
    fn the_ledger_keeps_ninety_days() {
        let mut l = Ledger::default();
        for day in 0..200 {
            l.add_bytes(day, 1);
        }
        assert_eq!(l.days.len(), 90, "the cap");
        assert_eq!(l.days[0].day, 110, "the oldest went first");
        l.prune(250);
        assert_eq!(
            l.days.first().map(|d| d.day),
            Some(161),
            "older than 90 days before today"
        );
        assert_eq!(l.days.len(), 39);
    }

    #[test]
    fn the_ledger_file_round_trips_and_drops_what_it_cannot_read() {
        let mut l = Ledger::default();
        l.add_bytes(20_400, 12_345);
        l.add_finished(20_400, true);
        l.add_bytes(20_401, 1);
        let text = l.encode();
        assert!(text.contains("day\t2025-11-08\t12345\t1\t1\n"), "{text}");
        assert_eq!(Ledger::decode(&text), l);

        assert_eq!(Ledger::decode(""), Ledger::default());
        assert_eq!(
            Ledger::decode("other\nday\t2025-11-08\t1\t0\t0\n"),
            Ledger::default()
        );
        let damaged = format!(
            "{text}day\t2025-11-08\t99\t0\t0\nday\t2025-02-30\t1\t0\t0\nday\tx\t1\t0\t0\n\
             day\t2025-11-10\t-1\t0\t0\nday\t2025-11-11\t5\t1\t3\nhalf\n"
        );
        let back = Ledger::decode(&damaged);
        assert_eq!(back.days.len(), 3, "{back:?}");
        assert_eq!(back.days[0].bytes, 12_345, "the first line of a day wins");
        assert_eq!(back.days[2].failed, 1, "never more failed than finished");

        let mut long = String::from("ruya-download-stats 1\n");
        for day in 0..120 {
            long.push_str(&format!("day\t{}\t1\t0\t0\n", format_day(day)));
        }
        assert_eq!(
            Ledger::decode(&long).days.len(),
            90,
            "a long file is capped too"
        );
    }
}
