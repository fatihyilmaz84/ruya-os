//! The local day of a moment and the proleptic Gregorian calendar, shared by the services that
//! keep per-day totals (`ruya-session`'s play ledger, the download stats of `ruya-store`). Pure
//! except `SystemZone`, which asks libc for the device time zone on Linux.

/// The device time zone: seconds east of UTC at a moment. Asked per moment, so a DST change is
/// honoured and a zone change (T-213) affects only what is counted afterwards.
pub trait Zone {
    fn offset_secs(&self, unix: i64) -> i64;
}

#[derive(Debug, Clone, Copy)]
pub struct FixedZone(pub i64);

impl Zone for FixedZone {
    fn offset_secs(&self, _unix: i64) -> i64 {
        self.0
    }
}

/// A zone given as a table of (from unix second, offset); the offset before the first entry is
/// the first entry's. For tests (a DST day) and as an example of the rule.
#[derive(Debug, Clone)]
pub struct TableZone(pub Vec<(i64, i64)>);

impl Zone for TableZone {
    fn offset_secs(&self, unix: i64) -> i64 {
        let mut offset = self.0.first().map_or(0, |e| e.1);
        for (from, off) in &self.0 {
            if unix >= *from {
                offset = *off;
            }
        }
        offset
    }
}

#[cfg(target_os = "linux")]
extern "C" {
    /// POSIX `tzset`, which the `libc` crate does not declare (as in `ruya-update`).
    fn tzset();
}

/// The system's zone through libc (Linux). `tzset` first: `localtime_r` alone reads the zone
/// once, and T-213 changes it while we run. Elsewhere it is UTC.
#[derive(Debug, Clone, Copy, Default)]
pub struct SystemZone;

impl Zone for SystemZone {
    #[cfg(target_os = "linux")]
    fn offset_secs(&self, unix: i64) -> i64 {
        let t: libc::time_t = unix;
        // SAFETY: `tm` is plain data that localtime_r fills in; both pointers are valid for the
        // call and localtime_r keeps no static buffer. `tzset` takes no pointer.
        let mut tm: libc::tm = unsafe { std::mem::zeroed() };
        let filled = unsafe {
            tzset();
            libc::localtime_r(&t, &mut tm)
        };
        if filled.is_null() {
            0
        } else {
            // `tm_gmtoff` is a `c_long`: already an i64 on x86_64, narrower elsewhere.
            #[allow(clippy::useless_conversion)]
            i64::from(tm.tm_gmtoff)
        }
    }

    #[cfg(not(target_os = "linux"))]
    fn offset_secs(&self, _unix: i64) -> i64 {
        0
    }
}

/// The local day number (days since 1970-01-01) of a moment.
pub fn day_of(unix: i64, zone: &dyn Zone) -> i32 {
    i32::try_from((unix + zone.offset_secs(unix)).div_euclid(86_400)).unwrap_or(0)
}

/// (year, month, day) of a day number (Howard Hinnant's civil_from_days).
pub fn civil_from_days(days: i32) -> (i32, u32, u32) {
    let z = i64::from(days) + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    (
        i32::try_from(y).unwrap_or(0),
        u32::try_from(m).unwrap_or(1),
        u32::try_from(d).unwrap_or(1),
    )
}

/// The day number of a calendar date (days_from_civil).
pub fn days_from_civil(y: i32, m: u32, d: u32) -> i32 {
    let y = i64::from(y) - i64::from(m <= 2);
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let mp = (i64::from(m) + 9) % 12;
    let doy = (153 * mp + 2) / 5 + i64::from(d) - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    i32::try_from(era * 146_097 + doe - 719_468).unwrap_or(0)
}

pub fn format_day(day: i32) -> String {
    let (y, m, d) = civil_from_days(day);
    format!("{y:04}-{m:02}-{d:02}")
}

/// "YYYY-MM-DD" to a day number; `None` for anything else (including 2026-02-31).
pub fn parse_day(s: &str) -> Option<i32> {
    let b = s.as_bytes();
    if b.len() != 10 || b[4] != b'-' || b[7] != b'-' {
        return None;
    }
    let num = |r: std::ops::Range<usize>| -> Option<u32> {
        let part = s.get(r)?;
        if !part.bytes().all(|c| c.is_ascii_digit()) {
            return None;
        }
        part.parse().ok()
    };
    let (y, m, d) = (num(0..4)?, num(5..7)?, num(8..10)?);
    if !(1..=12).contains(&m) || d == 0 {
        return None;
    }
    let y = i32::try_from(y).ok()?;
    let day = days_from_civil(y, m, d);
    (civil_from_days(day) == (y, m, d)).then_some(day)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn calendar_round_trips() {
        assert_eq!(format_day(0), "1970-01-01");
        assert_eq!(parse_day("1970-01-01"), Some(0));
        assert_eq!(parse_day("2026-11-07"), Some(days_from_civil(2026, 11, 7)));
        assert_eq!(
            format_day(parse_day("2024-02-29").unwrap_or(0)),
            "2024-02-29"
        );
        for day in [-800, 0, 59, 60, 19_000, 20_400, 40_000] {
            assert_eq!(parse_day(&format_day(day)), Some(day));
        }
        for bad in [
            "",
            "2026-2-3",
            "2026-02-30",
            "2026-13-01",
            "2026/02/03",
            "20260203",
            "2026-02-0x",
        ] {
            assert_eq!(parse_day(bad), None, "{bad}");
        }
    }

    #[test]
    fn a_moment_belongs_to_the_local_day() {
        let istanbul = FixedZone(3 * 3600);
        let t = 20_400 * 86_400 + 22 * 3600; // 22:00 UTC
        assert_eq!(day_of(t, &FixedZone(0)), 20_400);
        assert_eq!(day_of(t, &istanbul), 20_401); // 01:00 the next day
        assert_eq!(day_of(t, &FixedZone(-5 * 3600)), 20_400);
        assert_eq!(day_of(-1, &FixedZone(0)), -1); // before 1970
    }

    #[test]
    fn a_table_zone_follows_dst() {
        // Berlin, 2026-03-29: 01:00 UTC the clocks go from +1 to +2.
        let change = days_from_civil(2026, 3, 29) as i64 * 86_400 + 3600;
        let berlin = TableZone(vec![(0, 3600), (change, 7200)]);
        assert_eq!(berlin.offset_secs(change - 1), 3600);
        assert_eq!(berlin.offset_secs(change), 7200);
        assert_eq!(TableZone(vec![]).offset_secs(5), 0);
    }

    #[test]
    fn the_system_zone_answers() {
        // Whatever the host's zone is, the answer is a plausible offset.
        assert!(SystemZone.offset_secs(1_700_000_000).abs() <= 15 * 3600);
    }
}
