//! Why a Windows game died while it loaded (RUY-2272): the last lines it wrote to stderr.
//!
//! Wine says there what it could not do (its `err:` channel, which the launcher turns on:
//! [`crate::plan`]). The lines are kept in memory only, [`LINES`] of them, and told to the journal
//! only when the game ended with an error within [`WINDOW`] of its start ([`worth_telling`]). Of a game that
//! runs on, nothing is kept and nothing is said.
//!
//! Others write there too, and more: the graphics drivers say several lines for every device they try, while
//! Wine names the missing DLL once. So Wine's errors have the first right to a place, its loader's before the
//! others (RUY-2308).
//!
//! **The text is the game's**, so it is foreign: one line stays one line, without control characters
//! or direction overrides ([`ruya_ids::plain_char`]), at most [`CHARS`] characters, and a path below
//! the player's home is cut to its last part.

use std::collections::{BTreeSet, VecDeque};
use std::time::Duration;

/// How long after its start an end counts as "while it loaded".
pub const WINDOW: Duration = Duration::from_secs(60);
/// The most lines told.
pub const LINES: usize = 8;
/// The most characters of a line told.
pub const CHARS: usize = 256;
/// The most bytes of a line kept: more than is told, since cutting a path makes a line shorter.
const RAW: usize = 4 * CHARS;

/// The status of a game that SIGTERM ended.
const BY_STOP: u8 = 128 + 15;

/// Whether a game that ended with `status` after `took` gets its last lines told: it ended with an
/// error, not in a way its package declares normal (`exit_ok`), not by a stop, and soon. `stopped`
/// says that the launcher was told to stop; the game may be told first and be gone before that, so
/// an end by SIGTERM is a stop too.
pub fn worth_telling(status: u8, exit_ok: &BTreeSet<u8>, stopped: bool, took: Duration) -> bool {
    let stopped = stopped || status == BY_STOP;
    status != 0 && !exit_ok.contains(&status) && !stopped && took <= WINDOW
}

/// What a line is worth when there are more than [`LINES`], the most worth keeping last.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Worth {
    /// Not Wine's errors: the drivers, the runtime, the game itself.
    Other,
    /// Wine's `err:` channel.
    Wine,
    /// Wine's loader, `err:module:`: which DLL is missing.
    Loader,
}

/// The [`Worth`] of a line. Wine writes `err:module:import_dll ...`, after the ids of the process and the thread when it
/// says them (`0150:err:openxr:...`).
fn worth(line: &[u8]) -> Worth {
    let first = line
        .trim_ascii_start()
        .split(u8::is_ascii_whitespace)
        .next();
    let mut parts = first.unwrap_or_default().split(|b| *b == b':');
    if !parts.any(|p| p == b"err") {
        return Worth::Other;
    }
    match parts.next() {
        None => Worth::Other, // the word alone, without a channel's colon
        Some(b"module") => Worth::Loader,
        Some(_) => Worth::Wine,
    }
}

/// The last [`LINES`] lines of a stream; of more than that, the ones of the most [`Worth`].
#[derive(Debug, Default)]
pub struct Tail {
    lines: VecDeque<Vec<u8>>,
    /// The line that has not ended yet.
    open: Vec<u8>,
}

impl Tail {
    /// Take the next bytes of the stream.
    pub fn push(&mut self, bytes: &[u8]) {
        for piece in bytes.split_inclusive(|b| matches!(b, b'\n' | b'\r')) {
            let (text, ended) = match piece {
                [text @ .., b'\n' | b'\r'] => (text, true),
                text => (text, false),
            };
            let room = RAW - self.open.len();
            self.open.extend_from_slice(&text[..text.len().min(room)]);
            if ended {
                self.close();
            }
        }
    }

    fn close(&mut self) {
        if self.open.iter().all(u8::is_ascii_whitespace) {
            self.open.clear();
            return;
        }
        self.lines.push_back(std::mem::take(&mut self.open));
        if self.lines.len() > LINES {
            // min_by_key gives the first of equals: the oldest.
            let least = (0..self.lines.len()).min_by_key(|&i| worth(&self.lines[i]));
            self.lines.remove(least.unwrap_or(0));
        }
    }

    /// The lines as they may be told, the oldest first; `home` is the player's home folder.
    pub fn told(&mut self, home: Option<&str>) -> Vec<String> {
        self.close();
        self.lines.iter().map(|l| plain(l, home)).collect()
    }
}

/// One line as it may be told.
fn plain(line: &[u8], home: Option<&str>) -> String {
    let line: String = String::from_utf8_lossy(line)
        .trim()
        .chars()
        .map(|c| if ruya_ids::plain_char(c) { c } else { '?' })
        .collect();
    let line = match home {
        Some(home) => without_home(&line, home),
        None => line,
    };
    line.chars().take(CHARS).collect()
}

fn separator(c: char) -> bool {
    matches!(c, '/' | '\\')
}

fn quote(c: char) -> bool {
    matches!(c, '"' | '\'')
}

/// `text` with every path below `home` cut to its last part, and `home` itself to `~`. Wine writes
/// a path in more than one way (`/home/p/x`, `Z:\home\p\x`, `L"Z:\\home\\p\\x"`, in any case), and
/// `/home` is a link to `/var/home`, so the parts of `home` are looked for between any separators.
fn without_home(text: &str, home: &str) -> String {
    let mut parts: Vec<&str> = home.split('/').filter(|p| !p.is_empty()).collect();
    if parts.len() > 1 && parts[0] == "var" {
        parts.remove(0);
    }
    if parts.is_empty() {
        return text.to_string();
    }
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some((at, below)) = find_home(rest, &parts) {
        // The path starts before its home part (`Z:`, `/var`) and ends at its quote, before the next
        // path, or with the line: a name may hold spaces.
        let start = rest[..at]
            .rfind(|c: char| c.is_whitespace() || quote(c) || matches!(c, '=' | ',' | '('))
            .map_or(0, |i| {
                i + rest[i..].chars().next().map_or(1, char::len_utf8)
            });
        let end = below + path_end(&rest[below..]);
        out.push_str(&rest[..start]);
        match rest[below..end].rsplit(separator).next() {
            Some(last) if rest[below..end].contains(separator) && !last.is_empty() => {
                out.push_str(last)
            }
            _ => out.push('~'),
        }
        rest = &rest[end..];
    }
    out + rest
}

/// Where a path that goes on in `text` ends.
fn path_end(text: &str) -> usize {
    text.char_indices()
        .find(|&(i, c)| {
            let next = &text[i + c.len_utf8()..];
            let drive = next.get(1..3).is_some_and(|d| matches!(d, ":\\" | ":/"));
            quote(c) || (c.is_whitespace() && (next.starts_with('/') || drive))
        })
        .map_or(text.len(), |(i, _)| i)
}

/// The first place where the folders `parts` follow each other: where their first separator is, and
/// where the last of them ends.
fn find_home(text: &str, parts: &[&str]) -> Option<(usize, usize)> {
    text.match_indices(separator).find_map(|(at, _)| {
        let mut rest = &text[at..];
        for part in parts {
            let name = rest.trim_start_matches(separator);
            if name.len() == rest.len() || !name.get(..part.len())?.eq_ignore_ascii_case(part) {
                return None;
            }
            rest = &name[part.len()..];
        }
        // `/home/p10` is not below `/home/p1`.
        let whole = !rest
            .chars()
            .next()
            .is_some_and(|c| c.is_alphanumeric() || matches!(c, '-' | '_' | '.'));
        whole.then_some((at, text.len() - rest.len()))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn told(bytes: &[u8]) -> Vec<String> {
        let mut tail = Tail::default();
        tail.push(bytes);
        tail.told(Some("/var/home/ruya-p1"))
    }

    #[test]
    fn the_last_lines_are_kept_however_they_come() {
        let all: String = (1..=20).map(|n| format!("line {n}\n")).collect();
        let last: Vec<String> = (13..=20).map(|n| format!("line {n}")).collect();
        assert_eq!(told(all.as_bytes()), last);
        // A byte at a time, Windows line ends, empty lines, and a last line without its end.
        let mut tail = Tail::default();
        for b in b"one\r\n\r\n   \ntwo\nthree" {
            tail.push(&[*b]);
        }
        assert_eq!(tail.told(None), ["one", "two", "three"]);
        assert!(told(b"").is_empty());
    }

    /// The lines of a console on 0.0.134 (`launch-windows`), where the DLL's was pushed out.
    #[test]
    fn the_missing_dll_is_told_whatever_else_is_written() {
        let driver = "radv/amdgpu: failed to initialize device.\n\
                      MESA: info: could not get caps: Function not implemented\n\
                      MESA: error: vdrm_device_connect failed\n";
        let dll = "0148:err:module:import_dll Library NOSUCH.dll (which is needed by L\"C:\\\\check.exe\") not found";
        let xr = "0148:err:openxr:get_vulkan_extensions Error getting openxr_vulkan_instance_extensions, status 0x2.";
        let all = format!("{driver}{dll}\n{}{xr}\n", driver.repeat(4));
        let lines = told(all.as_bytes());
        assert_eq!(lines.len(), LINES);
        assert_eq!(lines[0], dll, "the oldest first");
        assert_eq!(
            lines[1..7],
            driver.repeat(2).lines().collect::<Vec<_>>()[..]
        );
        assert_eq!(lines[7], xr);
        // Other errors of Wine do not push it out either, and another line then has no place.
        let xrs = format!("{xr}\n").repeat(20);
        let lines = told(format!("{dll}\n{xrs}{driver}").as_bytes());
        assert_eq!(lines[0], dll);
        assert_eq!(lines[1..], [xr; LINES - 1]);
        // Of the loader's own, the last ones.
        let own: Vec<String> = (1..=9).map(|n| format!("err:module:f {n}")).collect();
        assert_eq!(told(own.join("\n").as_bytes()), own[1..]);
    }

    #[test]
    fn a_line_is_worth_what_its_channel_is() {
        for (line, want) in [
            ("err:module:import_dll x", Worth::Loader),
            ("0024:0028:err:module:f x", Worth::Loader),
            ("0150:err:ole:f module: x", Worth::Wine),
            (" err: L\"x\"", Worth::Wine),
            ("MESA: error: x", Worth::Other),
            ("warn:module:f err:module:x", Worth::Other),
            ("my err:module: x", Worth::Other),
            ("err", Worth::Other),
            ("", Worth::Other),
        ] {
            assert_eq!(worth(line.as_bytes()), want, "{line}");
        }
    }

    #[test]
    fn a_line_is_bounded_and_plain() {
        let mut long = vec![b'x'; 1 << 20];
        long.extend(b"\nafter\n");
        assert_eq!(told(&long), ["x".repeat(CHARS), "after".to_string()]);
        let mut tail = Tail::default();
        tail.push(&long[..1 << 20]);
        assert_eq!(tail.open.len(), RAW, "no more is kept of an endless line");
        assert_eq!(
            told("a\u{1b}[31mb\tc\u{202e}d\u{0}e".as_bytes()),
            ["a?[31mb?c?d?e"]
        );
        assert_eq!(told(b"bad \xff byte"), ["bad \u{fffd} byte"]);
        assert_eq!(
            told("\u{e9}".repeat(300).as_bytes()),
            ["\u{e9}".repeat(256)]
        );
    }

    #[test]
    fn a_path_below_the_home_is_cut_to_its_last_part() {
        for (line, want) in [
            ("no /var/home/ruya-p1/.var/app/x/My Game/a.dll", "no a.dll"),
            ("no /home/ruya-p1/a.dll", "no a.dll"),
            (
                r#"err:module: L"Z:\\var\\home\\ruya-p1\\G\\DINPUT8.dll" failed"#,
                r#"err:module: L"DINPUT8.dll" failed"#,
            ),
            (r"Z:\VAR\Home\Ruya-P1\a b\c d.exe", "c d.exe"),
            ("HOME=/var/home/ruya-p1", "HOME=~"),
            ("'/home/ruya-p1/' gone", "'~' gone"),
            (
                "from /home/ruya-p1/a/b to /app/payload/c",
                "from b to /app/payload/c",
            ),
            (
                r"from /home/ruya-p1/a/b to Z:\home\ruya-p1\d\e",
                "from b to e",
            ),
            ("'/home/ruya-p1/a' '/home/ruya-p1/b'", "'a' 'b'"),
            // Not the player's: left as it is.
            ("/app/payload/Hop.exe", "/app/payload/Hop.exe"),
            ("/home/ruya-p10/a/b", "/home/ruya-p10/a/b"),
            (r"C:\windows\system32\x.dll", r"C:\windows\system32\x.dll"),
            ("home/ruya-p1 1/2", "home/ruya-p1 1/2"),
        ] {
            assert_eq!(told(line.as_bytes()), [want], "{line}");
        }
        let any = "/home/ruya-p1/a \u{e9}/\u{e9}";
        assert_eq!(plain(any.as_bytes(), None), any);
        assert_eq!(plain(any.as_bytes(), Some("/")), any);
    }

    #[test]
    fn only_an_early_end_with_an_error_is_told() {
        let ok = BTreeSet::from([3]);
        let soon = Duration::from_secs(5);
        assert!(worth_telling(99, &ok, false, soon));
        assert!(worth_telling(139, &ok, false, WINDOW));
        assert!(!worth_telling(0, &ok, false, soon));
        assert!(!worth_telling(3, &ok, false, soon), "declared normal");
        assert!(!worth_telling(1, &ok, true, soon), "a stop");
        assert!(!worth_telling(143, &ok, false, soon), "told before us");
        assert!(!worth_telling(99, &ok, false, WINDOW + soon), "it ran");
    }
}
