//! A child process with a time limit and its stdout captured (used by `systemd`, which is
//! Linux-only; kept here so its tests run on every host).

use std::io::{Read, Write};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// The most stdout any child may give (`systemctl show` of many units is a few hundred KiB at
/// most): more is refused, so no child makes this root service buffer without limit.
pub(crate) const MAX_OUTPUT: usize = 4 * 1024 * 1024;

/// How a bounded child ended: its exit code (`None` when a signal ended it) and its stdout, byte for byte.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Ran {
    pub code: Option<i32>,
    pub out: Vec<u8>,
}

impl Ran {
    /// Its stdout as text; what is not UTF-8 is replaced.
    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.out).into_owned()
    }
}

/// Runs `args` with its stdout captured, for at most `limit` (then it is killed). The output on
/// success; `None` (logged) on a failure or a timeout. The output is read while the child runs,
/// so an answer larger than the pipe buffer never blocks it; more than `MAX_OUTPUT` is refused.
pub(crate) fn run_bounded(args: &[String], limit: Duration) -> Option<String> {
    match run_bounded_status(args, limit)? {
        (true, out) => Some(out),
        (false, _) => {
            eprintln!("ruya-session: {} failed", args.join(" "));
            None
        }
    }
}

/// Like `run_bounded`, but a child that exits non-zero still gives its output: `(success,
/// stdout)`. `None` only when it could not be run or did not exit in time (both logged). A
/// non-zero exit is not logged: the caller decides what it means.
pub(crate) fn run_bounded_status(args: &[String], limit: Duration) -> Option<(bool, String)> {
    run_capped(args, limit, MAX_OUTPUT).map(|ran| (ran.code == Some(0), ran.text()))
}

/// The child of `run_bounded_status` with its exit code, and with at most `cap` bytes of stdout:
/// a child that writes more is refused (`None`, logged), whatever its exit; the reader stops at
/// the cap, so a child that goes on writing ends on the closed pipe or at `limit`. A helper that
/// runs as a profile user (`steam-probe`) is read with a small cap.
pub(crate) fn run_capped(args: &[String], limit: Duration, cap: usize) -> Option<Ran> {
    run_watched(args, None, limit, cap, || ())
}

/// `run_capped` for a child that is asked on its standard input: it reads `input`, then the end of it. `input` must
/// fit in a pipe (4 KiB always do), as it is written before anything is read. `watch` is called about every 20 ms
/// while the child runs, and may take its time: the output is read meanwhile.
pub(crate) fn run_watched(
    args: &[String],
    input: Option<&[u8]>,
    limit: Duration,
    cap: usize,
    mut watch: impl FnMut(),
) -> Option<Ran> {
    let what = args.join(" ");
    let stdin = input.map_or_else(Stdio::null, |_| Stdio::piped());
    let mut child = match Command::new(&args[0])
        .args(&args[1..])
        .stdin(stdin)
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()
    {
        Ok(child) => child,
        Err(err) => {
            eprintln!("ruya-session: {what}: {err}");
            return None;
        }
    };
    if let (Some(mut stdin), Some(input)) = (child.stdin.take(), input) {
        // A child that ended already says so by its exit. Dropped here: the child reads the end.
        if let Err(err) = stdin.write_all(input) {
            eprintln!("ruya-session: {what}: its input: {err}");
        }
    }
    let reader = child.stdout.take().map(|stdout| {
        std::thread::spawn(move || {
            let mut bytes = Vec::new();
            // One byte past the cap tells a full answer from one that is too long.
            let _ = stdout.take(cap as u64 + 1).read_to_end(&mut bytes);
            bytes
        })
    });
    let collect = |reader: Option<std::thread::JoinHandle<Vec<u8>>>| {
        reader.and_then(|r| r.join().ok()).unwrap_or_default()
    };
    let deadline = Instant::now() + limit;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                let bytes = collect(reader);
                if bytes.len() > cap {
                    eprintln!("ruya-session: {what}: more than {cap} bytes of output, refused");
                    return None;
                }
                return Some(Ran {
                    code: status.code(),
                    out: bytes,
                });
            }
            Ok(None) if Instant::now() >= deadline => {
                let _ = child.kill();
                let _ = child.wait();
                // The output is thrown away: the reader is detached, not joined (a grandchild
                // holding the pipe open must not hold us up).
                drop(reader);
                eprintln!("ruya-session: {what}: no answer in {} s", limit.as_secs());
                return None;
            }
            Ok(None) => {
                watch();
                std::thread::sleep(Duration::from_millis(20));
            }
            Err(err) => {
                eprintln!("ruya-session: {what}: {err}");
                let _ = child.kill();
                let _ = child.wait();
                drop(reader);
                return None;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The test binary re-invoked as the child (portable): `RUYA_BOUNDED_CHILD` picks what it does.
    #[test]
    fn child_entry() {
        // Only a re-invoked child acts; this process, which set the variable, must not.
        let parent = std::env::var("RUYA_BOUNDED_PARENT").ok();
        if parent.as_deref() == Some(std::process::id().to_string().as_str()) {
            return;
        }
        match std::env::var("RUYA_BOUNDED_CHILD").as_deref() {
            Ok("big") => {
                let chunk = vec![b'x'; 1024];
                let mut out = std::io::stdout().lock();
                for _ in 0..300 {
                    // A reader that stopped at its cap closed the pipe: leave without libtest's summary.
                    // Returning would let libtest write it to the closed stdout and print "error: io error
                    // when listing tests: BrokenPipe" on the inherited stderr (RUY-1228).
                    if out.write_all(&chunk).is_err() {
                        std::process::exit(0);
                    }
                }
                let _ = out.flush();
            }
            Ok("echo") => {
                // Ends only when its input does.
                let mut asked = Vec::new();
                std::io::stdin().read_to_end(&mut asked).expect("stdin");
                let mut out = std::io::stdout().lock();
                out.write_all(b"<").expect("stdout");
                out.write_all(&asked).expect("stdout");
                out.write_all(b">").expect("stdout");
            }
            Ok("hang") => std::thread::sleep(Duration::from_secs(60)),
            Ok("fail") => {
                println!("inactive");
                std::process::exit(3);
            }
            _ => {}
        }
    }

    fn child(mode: &str) -> Vec<String> {
        // Not `env`: the mode rides in the environment of this process, set before the spawn.
        std::env::set_var("RUYA_BOUNDED_PARENT", std::process::id().to_string());
        std::env::set_var("RUYA_BOUNDED_CHILD", mode);
        vec![
            std::env::current_exe()
                .unwrap()
                .to_string_lossy()
                .into_owned(),
            "--exact".into(),
            "bounded::tests::child_entry".into(),
            "--nocapture".into(),
        ]
    }

    // One test, so the env var is never set by two at once.
    #[test]
    fn captures_big_output_kills_hanging_child_and_keeps_failed_output() {
        let started = Instant::now();
        let out = run_bounded(&child("big"), Duration::from_secs(20)).expect("big answer");
        assert_eq!(out.matches('x').count(), 300 * 1024);
        assert!(started.elapsed() < Duration::from_secs(15), "took too long");

        let started = Instant::now();
        assert!(run_bounded(&child("hang"), Duration::from_millis(500)).is_none());
        // The child sleeps 60 s, so any return well under that proves the kill: a missing kill
        // leaves `wait` blocked for the whole sleep. 30 s leaves the child's start (the spawn is
        // timed too) a 30 s margin on a loaded machine; it is not tuned to a measured time.
        assert!(
            started.elapsed() < Duration::from_secs(30),
            "the kill did not end the child"
        );

        let (ok, out) = run_bounded_status(&child("fail"), Duration::from_secs(20)).unwrap();
        assert!(!ok);
        assert!(out.contains("inactive"));
        assert!(run_bounded(&child("fail"), Duration::from_secs(20)).is_none());
        // The exit code comes through.
        let ran = run_capped(&child("fail"), Duration::from_secs(20), 1024).unwrap();
        assert_eq!(ran.code, Some(3));

        // An answer over the cap is refused, quickly (the reader stops at the cap).
        let started = Instant::now();
        assert!(run_capped(&child("big"), Duration::from_secs(20), 64 * 1024).is_none());
        assert!(started.elapsed() < Duration::from_secs(15), "took too long");
        let ran = run_capped(&child("big"), Duration::from_secs(20), 1024 * 1024).unwrap();
        assert_eq!(
            ran.text().matches('x').count(),
            300 * 1024,
            "under the cap is whole"
        );

        // A child is asked on its standard input, whose end it sees; its answer comes back byte for byte.
        let asked = [&[0xff, 0x00][..], &[b'a'; 4096]].concat();
        let mut looks = 0;
        let ran = run_watched(
            &child("echo"),
            Some(&asked),
            Duration::from_secs(20),
            1024 * 1024,
            || looks += 1,
        )
        .unwrap();
        assert_eq!(ran.code, Some(0));
        let want = [&b"<"[..], &asked, &b">"[..]].concat();
        assert!(
            ran.out.windows(want.len()).any(|w| w == want),
            "{} bytes",
            ran.out.len()
        );
        assert!(looks > 0, "nobody watched");
        // Without one the child reads nothing.
        let ran = run_capped(&child("echo"), Duration::from_secs(20), 1024 * 1024).unwrap();
        assert!(ran.text().contains("<>"));
    }
}
