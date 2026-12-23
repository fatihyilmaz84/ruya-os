//! What keeps a hostile caller small: a token bucket per caller and the checks every string
//! argument of the door passes before anything else reads it (ADR-022: "rate-limits, sanitises
//! every string and size"). Pure; time is passed in.

use std::collections::HashMap;
use std::hash::Hash;
use std::time::{Duration, Instant};

/// A burst of `capacity` calls, then one more every `refill`. A bucket that is full again is the
/// same as a new one, so it can be forgotten (`Buckets::forget_full`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rate {
    pub capacity: u32,
    pub refill: Duration,
}

/// The door's rate for each unique bus name and each app instance: a burst of 10, then 2 a second.
pub const CALLER_RATE: Rate = Rate {
    capacity: 10,
    refill: Duration::from_millis(500),
};

#[derive(Debug, Clone, Copy)]
struct Bucket {
    tokens: u32,
    /// When the last token was added (or the bucket was made).
    at: Instant,
}

impl Bucket {
    fn refill(&mut self, rate: Rate, now: Instant) {
        if self.tokens >= rate.capacity || rate.refill.is_zero() {
            self.tokens = rate.capacity;
            self.at = now;
            return;
        }
        let gone = now.saturating_duration_since(self.at);
        let earned = gone.as_nanos() / rate.refill.as_nanos();
        let earned = u32::try_from(earned).unwrap_or(u32::MAX);
        if earned > 0 {
            self.tokens = self.tokens.saturating_add(earned).min(rate.capacity);
            // The part of a token not earned yet is kept, so a steady caller is not cheated.
            self.at += rate.refill * earned.min(rate.capacity);
            if self.tokens == rate.capacity {
                self.at = now;
            }
        }
    }
}

/// One bucket per key (a unique name, an instance).
#[derive(Debug)]
pub struct Buckets<K> {
    rate: Rate,
    buckets: HashMap<K, Bucket>,
}

impl<K: Eq + Hash + Clone> Buckets<K> {
    pub fn new(rate: Rate) -> Self {
        Buckets {
            rate,
            buckets: HashMap::new(),
        }
    }

    /// Takes one token of `key`'s bucket; false (and nothing taken) when it is empty.
    pub fn take(&mut self, key: &K, now: Instant) -> bool {
        let rate = self.rate;
        let bucket = self.buckets.entry(key.clone()).or_insert(Bucket {
            tokens: rate.capacity,
            at: now,
        });
        bucket.refill(rate, now);
        if bucket.tokens == 0 {
            return false;
        }
        bucket.tokens -= 1;
        true
    }

    /// Drops `key`'s bucket (its name left the bus).
    pub fn forget(&mut self, key: &K) {
        self.buckets.remove(key);
    }

    /// Drops every bucket that is full again: it is the same as a new one, so nothing is lost and
    /// the map does not grow with keys that are gone.
    pub fn forget_full(&mut self, now: Instant) {
        let rate = self.rate;
        self.buckets.retain(|_, b| {
            b.refill(rate, now);
            b.tokens < rate.capacity
        });
    }

    pub fn len(&self) -> usize {
        self.buckets.len()
    }

    pub fn is_empty(&self) -> bool {
        self.buckets.is_empty()
    }
}

/// Why a string argument was refused.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BadText {
    Empty,
    /// More than the argument's maximum, in bytes.
    TooLong,
    /// Not UTF-8 (a byte argument).
    NotUtf8,
    /// A control character (`char::is_control`: C0, DEL and C1).
    Control,
}

/// The checks of a string argument: not empty, at most `max` bytes, no control character. The
/// first gate of every string the door accepts; the argument's own form (an id, a key) is checked
/// after it.
pub fn text(s: &str, max: usize) -> Result<&str, BadText> {
    if s.is_empty() {
        return Err(BadText::Empty);
    }
    if s.len() > max {
        return Err(BadText::TooLong);
    }
    if s.chars().any(char::is_control) {
        return Err(BadText::Control);
    }
    Ok(s)
}

/// `text` for bytes from a file or a byte-array argument: UTF-8 first.
pub fn text_bytes(bytes: &[u8], max: usize) -> Result<&str, BadText> {
    if bytes.len() > max {
        return Err(BadText::TooLong);
    }
    let s = std::str::from_utf8(bytes).map_err(|_| BadText::NotUtf8)?;
    text(s, max)
}

/// The longest profile id, app id, capability key, scope and event name the door takes.
pub const MAX_PROFILE_ID: usize = ruya_ids::MAX_PROFILE_ID;
pub const MAX_APP_ID: usize = 255;
/// A capability key: `rom.` and a SHA-1 is 44 bytes, `roms.` and the longest system id 37.
pub const MAX_CAPABILITY: usize = 64;
/// A ROM entry id (`GrantLaunch`): `ruya_ids::valid_entry_id` is exact; this bounds the text first.
pub const MAX_ROM_ID: usize = 64;
/// `app-flatpak-` + an escaped app id (each `-` four bytes) + `-` + an instance id + `.scope`,
/// bounded by systemd's unit-name limit.
pub const MAX_SCOPE: usize = 255;
pub const MAX_EVENT: usize = 16;

/// The ROM door's limits (ADR-048 A10 point 4, A11 points 1 and 2; `roms.rs`).
/// A request id (`AnswerAccess`, `CancelRomAccess`): the door makes 32 hex digits; this bounds the
/// text first.
pub const MAX_REQUEST: usize = 64;
/// A request's `scope` and `ListRoms`' scope (`pick`, `hash`, `system`, `all`, `held` or a system
/// id).
pub const MAX_ROM_SCOPE: usize = ruya_ids::MAX_SYSTEM_ID;
/// The SHA-1s of one `hash` request.
pub const MAX_SHA1S: usize = 16;
/// The keys of a request's `args` dict: the most a scope takes (`pick`: `system` and `several`).
/// The adapter refuses a longer dict before it copies any of it.
pub const MAX_ROM_ARGS: usize = 2;
/// A key of a request's `args` dict, in bytes: the longest a scope takes is `several` (7), the
/// bound is generous to the next one.
pub const MAX_ROM_ARG_KEY: usize = 16;
/// A string of a request's `args` (a `system` id, a SHA-1) or one element of its string array, in
/// bytes: the longest valid one is a SHA-1's 40 hex digits.
pub const MAX_ROM_ARG_TEXT: usize = 64;
/// The records of one `ListRoms` page, and of one GameData1 `ListEntries` page.
pub const MAX_PAGE: u32 = ruya_ids::MAX_PAGE as u32;
/// The fds the door holds in flight at once, every instance together; beyond it `OpenRom` is
/// `rate-limited` and every fd of that call is closed. The seat counts each fd once; the process
/// holds each counted fd up to [`FD_COPIES`] times, which the unit's file limit ([`LIMIT_NOFILE`])
/// covers.
pub const MAX_FDS_IN_FLIGHT: usize = ruya_ids::MAX_FDS_IN_FLIGHT;
/// How many of those the art calls (`OpenRomArt`, the manager's `OpenArt`) hold at most, every
/// instance together (ADR-048 A33 point 5): covers never keep a ROM from opening.
pub const MAX_ART_FDS: usize = 128;
const _: () = assert!(ruya_ids::MAX_ART_IDS <= MAX_ART_FDS);
const _: () = assert!(MAX_ART_FDS + ruya_ids::MAX_ENTRY_MEMBERS <= MAX_FDS_IN_FLIGHT);
/// How many descriptors one counted fd is in the process at its peak, in two separate windows of an
/// `OpenRom`: while GameData1's reply is read (zvariant's `OwnedFd::deserialize` dups each fd, so
/// the reply message and the copies live together until the reply is dropped), and while the
/// door's own reply is sent (zvariant's `add_fd` dups each fd into the outgoing message while the
/// held members live on). Never three at once.
pub const FD_COPIES: usize = 2;
/// The descriptors the process holds apart from the ROM fds in flight: the bus connections, the
/// identity helper's socket, the state files, the timers and the executor.
pub const BASE_FDS: usize = 256;
/// `LimitNOFILE=` of `ruya-platform.service` (soft and hard alike; `tests/units.rs` checks the
/// unit says this number): the ROM fds in flight at their peak plus the base, with room to spare.
pub const LIMIT_NOFILE: usize = 4096;
const _: () = assert!(FD_COPIES * MAX_FDS_IN_FLIGHT + BASE_FDS <= LIMIT_NOFILE);
/// How long a request waits for its answer before it ends `cancelled`.
pub const REQUEST_FOR: Duration = Duration::from_secs(600);
/// How long after its first call an instance's `hash` and `pick` requests wait for its launch record
/// before the shell is asked (ADR-048 A24): one look of ruya-session for the scope (1 s) and
/// `GrantLaunch`'s 2 s call, on a loaded boot.
pub const LAUNCH_RECORD_WAIT: Duration = Duration::from_secs(8);
/// The most instances the door keeps the first call's time of. One past it is not kept: its requests
/// go to the shell at once, as before A24 (a sandbox can start sub-sandboxes, each an instance).
pub const MAX_IDENTIFIED: usize = 4096;
/// After this many requests the player cancelled or denied, an instance's every further request
/// ends `cancelled` at once until it ends.
pub const MAX_REFUSALS: u32 = 3;

/// The manager door's limits (ADR-048 A12.8; `roms_manage.rs`). Its pages and the ids of `Delete`
/// and `SetSystem` are [`MAX_PAGE`].
/// A job id (`CancelJob`, `AnswerManage`'s `job`): GameData1 makes it; this bounds the text.
pub const MAX_JOB_ID: usize = 64;
/// `Candidates`' records.
pub const MAX_CANDIDATES: usize = 50;
/// `Candidates`' query and `FixMatch`'s `title`.
pub const MAX_QUERY: usize = ruya_ids::MAX_ROM_QUERY;
/// `FixMatch`'s `match` (a candidate's opaque id).
pub const MAX_MATCH: usize = ruya_ids::MAX_ROM_MATCH;
/// A setting's key (`SetSetting`).
pub const MAX_SETTING: usize = 32;

/// The bounds of an `a{sv}` (or one `v`) argument, checked on the borrowed message before any of
/// it is copied (`roms_dbus::args_within`): its keys, a key's bytes, a string's or an array
/// element's bytes, an array's elements.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DictBounds {
    pub keys: usize,
    pub key: usize,
    pub text: usize,
    pub array: usize,
}

/// A ROM request's `args` (RUY-1369).
pub const ROM_ARGS: DictBounds = DictBounds {
    keys: MAX_ROM_ARGS,
    key: MAX_ROM_ARG_KEY,
    text: MAX_ROM_ARG_TEXT,
    array: MAX_SHA1S,
};

/// The manager door's dicts and values: `ListEntries`' filter (at most its four keys `system`,
/// `ids`, `location`, `state`; up to [`MAX_PAGE`] ids), `StartImport`'s args, `FixMatch`'s fix
/// (a `title` of up to [`MAX_QUERY`] bytes) and `SetSetting`'s value.
pub const MANAGE_ARGS: DictBounds = DictBounds {
    keys: 4,
    key: MAX_ROM_ARG_KEY,
    text: MAX_QUERY,
    array: MAX_PAGE as usize,
};

/// The largest message the system bus carries, header and body together: 128 MiB. dbus-broker
/// refuses a larger one when it reads it (`MESSAGE_SIZE_MAX`, `src/dbus/message.h`, read at its
/// tag v37 and on main, 2026-12-12; the bus configuration's `max_message_size` limit is parsed by
/// dbus-broker-launch and applied nowhere), and zbus refuses the same when it reads or builds one
/// (`message::header::MAX_MESSAGE_SIZE`, zbus 5; the test below holds it to this number). It is
/// what a call can cost the doors before admission (RUY-1390, Platform1.xml's RomsManage comment):
/// zbus decodes the message's arguments before the door runs, and the door reads nothing of them
/// into its own types until the caller is admitted; [`MANAGE_ARGS`] and [`ROM_ARGS`] bound what
/// it reads after that.
pub const BUS_MESSAGE_MAX: usize = 128 << 20;

#[cfg(test)]
mod tests {
    use super::*;

    /// RUY-1390: zbus builds a message of [`BUS_MESSAGE_MAX`] bytes and refuses one byte more, so
    /// the number the contract documents is the library's (and dbus-broker's, read in its source).
    #[test]
    fn the_bus_message_limit_is_zbus_own() {
        // A method call whose body is one string (copied whole, not byte by byte): its header,
        // padded to 8, then the string's length, its bytes and a NUL.
        let build = |len: usize| {
            let header = zbus::message::Message::method_call("/a", "M")
                .expect("a call")
                .build(&())
                .expect("an empty call")
                .data()
                .len();
            let body = "a".repeat(len);
            let message = zbus::message::Message::method_call("/a", "M")
                .expect("a call")
                .build(&(body,));
            (header, message.map(|m| m.data().len()))
        };
        let (header, _) = build(0);
        // The empty call's header gains a signature field for the body: measure the real one.
        let fits = BUS_MESSAGE_MAX - header - 64;
        let (_, built) = build(fits);
        let size = built.expect("a message under the limit is built");
        let over = fits + (BUS_MESSAGE_MAX - size) + 1;
        let (_, refused) = build(over);
        assert!(
            matches!(refused, Err(zbus::Error::ExcessData)),
            "one byte past {BUS_MESSAGE_MAX}: {:?}",
            refused.map(|_| ())
        );
        let (_, exact) = build(over - 1);
        assert_eq!(exact.expect("exactly the limit is built"), BUS_MESSAGE_MAX);
    }

    const RATE: Rate = Rate {
        capacity: 3,
        refill: Duration::from_secs(1),
    };

    #[test]
    fn the_page_cap_is_gamedatas_and_the_contracts() {
        assert_eq!(MAX_PAGE as usize, ruya_ids::MAX_PAGE);
        assert_eq!(MAX_PAGE, 500, "the number the D-Bus XML states");
    }

    #[test]
    fn a_burst_then_one_per_refill() {
        let t0 = Instant::now();
        let mut b = Buckets::new(RATE);
        let k = ":1.5".to_owned();
        assert!(b.take(&k, t0) && b.take(&k, t0) && b.take(&k, t0));
        assert!(!b.take(&k, t0), "the burst is spent");
        assert!(!b.take(&k, t0 + Duration::from_millis(999)));
        assert!(b.take(&k, t0 + Duration::from_secs(1)), "one token back");
        assert!(!b.take(&k, t0 + Duration::from_millis(1500)));
        // Never more than the capacity, however long it waited.
        let later = t0 + Duration::from_secs(3600);
        assert!(b.take(&k, later) && b.take(&k, later) && b.take(&k, later));
        assert!(!b.take(&k, later));
    }

    #[test]
    fn each_key_has_its_own_bucket() {
        let t0 = Instant::now();
        let mut b = Buckets::new(RATE);
        let (a, c) = (":1.5".to_owned(), ":1.6".to_owned());
        for _ in 0..3 {
            assert!(b.take(&a, t0));
        }
        assert!(!b.take(&a, t0));
        assert!(b.take(&c, t0), "another caller is not slowed by the first");
    }

    #[test]
    fn a_refused_call_takes_nothing() {
        let t0 = Instant::now();
        let mut b = Buckets::new(RATE);
        let k = 1u32;
        for _ in 0..3 {
            assert!(b.take(&k, t0));
        }
        for _ in 0..100 {
            assert!(!b.take(&k, t0 + Duration::from_millis(500)));
        }
        assert!(
            b.take(&k, t0 + Duration::from_secs(1)),
            "the flood did not push it back"
        );
    }

    #[test]
    fn forgetting_keeps_a_spent_bucket() {
        let t0 = Instant::now();
        let mut b = Buckets::new(RATE);
        let (spent, used) = (1u32, 2u32);
        for _ in 0..3 {
            assert!(b.take(&spent, t0));
        }
        assert!(b.take(&used, t0));
        b.forget_full(t0);
        assert_eq!(b.len(), 2, "neither is full yet");
        assert!(!b.take(&spent, t0), "a forgotten-full pass is no refill");
        b.forget_full(t0 + Duration::from_secs(1));
        assert_eq!(b.len(), 1, "the used one is full again");
        b.forget(&spent);
        assert!(b.is_empty());
    }

    #[test]
    fn text_arguments() {
        assert_eq!(text("org.example.Racer", 255), Ok("org.example.Racer"));
        assert_eq!(text("", 10), Err(BadText::Empty));
        assert_eq!(text(&"x".repeat(11), 10), Err(BadText::TooLong));
        assert_eq!(text(&"x".repeat(10), 10), Ok("xxxxxxxxxx"));
        assert_eq!(text("é", 1), Err(BadText::TooLong), "bytes, not characters");
        for bad in ["a\nb", "a\u{0}b", "a\u{7f}", "a\u{85}b", "tab\t"] {
            assert_eq!(text(bad, 10), Err(BadText::Control), "{bad:?}");
        }
        assert_eq!(text("名前", 10), Ok("名前"));
    }

    #[test]
    fn byte_arguments() {
        assert_eq!(text_bytes(b"abc", 3), Ok("abc"));
        assert_eq!(text_bytes(&[0xff, 0xfe], 3), Err(BadText::NotUtf8));
        assert_eq!(text_bytes(b"abcd", 3), Err(BadText::TooLong));
        assert_eq!(text_bytes(b"a\x1bb", 3), Err(BadText::Control));
    }
}
