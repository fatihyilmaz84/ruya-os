//! The client `ruya-library` asks the helper with: one picture's bytes in, one WebP out, and
//! nothing decoded on this side. What comes back is untrusted: the length is within the role's
//! cap, the body is exactly that long and its WebP header holds; everything else is no picture.
//!
//! [`vet`] blocks for up to [`TOTAL`] + [`WAIT`], 45 s. That is only fine because **one worker
//! waits, never an answer of Library1** (ADR-063 point 7): do not call it where a D-Bus call or
//! the scan waits for it.

use std::fmt;
use std::io;
use std::path::Path;
use std::time::{Duration, Instant};

use ruya_play_art::Role;
use ruya_seqpacket::body::{chunks, webp_header_ok, Body, MAX_HEADER};
use ruya_seqpacket::client::{Client, Exchange};
use ruya_seqpacket::WireError;

use crate::{Answer, Refusal, Request, SOCKET};

/// How long one send or one receive may take. The longest is the wait for the WebP while the
/// helper decodes, well under a second for a picture within any role's limits.
pub const WAIT: Duration = Duration::from_secs(10);
/// How long the whole exchange may take, the connecting included, looked at before each send and
/// receive: longer than the helper's own end (`RuntimeMaxSec=30s`), so this only ends one that drips.
pub const TOTAL: Duration = Duration::from_secs(35);

/// Why there is no WebP, in the two kinds that differ in what the caller does next (ADR-063 point
/// 7, as built). The line between them is the moment the whole source has been sent.
#[derive(Debug)]
pub enum NoPicture {
    /// The helper never had the whole source: no connection, the socket's connection limit, a
    /// unit that did not start, another peer. It says nothing about the picture: try again at the
    /// next refresh, and ask for no other picture in this one.
    Unreachable(Why),
    /// The helper had the whole source and no WebP came of it: it was refused, or the helper
    /// crashed, hung, or answered off the wire. Do not try these bytes again before a restart, or
    /// one bad picture holds the worker at every refresh.
    Refused(Why),
}

/// What happened, for the journal.
#[derive(Debug)]
pub enum Why {
    /// The source is empty or over its role's cap; the helper was not asked.
    Size(usize),
    /// The helper's own word.
    Word(Refusal),
    /// The answer broke the wire.
    Wire(WireError),
    /// The connection failed or one send or receive took longer than [`WAIT`].
    Io(io::Error),
    /// The exchange took longer than [`TOTAL`].
    TooLong,
}

impl fmt::Display for NoPicture {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            NoPicture::Unreachable(why) => write!(f, "the picture helper is unreachable: {why}"),
            NoPicture::Refused(why) => write!(f, "the picture is refused: {why}"),
        }
    }
}

impl fmt::Display for Why {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Why::Size(n) => write!(f, "{n} bytes are outside its role's cap"),
            Why::Word(r) => f.write_str(r.as_str()),
            Why::Wire(e) => write!(f, "the answer broke the wire: {e}"),
            Why::Io(e) => write!(f, "the connection: {e}"),
            Why::TooLong => f.write_str("it took too long"),
        }
    }
}

impl From<WireError> for Why {
    fn from(e: WireError) -> Why {
        Why::Wire(e)
    }
}

impl From<io::Error> for Why {
    fn from(e: io::Error) -> Why {
        Why::Io(e)
    }
}

/// The WebP the helper makes of `source`, a picture of `role`. Blocks (module docs).
pub fn vet(role: Role, source: &[u8]) -> Result<Vec<u8>, NoPicture> {
    ask(|| connect(Path::new(SOCKET)), role, source, TOTAL)
}

#[cfg(target_os = "linux")]
fn connect(socket: &Path) -> io::Result<Client> {
    ruya_seqpacket::connect(socket, WAIT).map(Client)
}

#[cfg(not(target_os = "linux"))]
fn connect(socket: &Path) -> io::Result<Client> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        format!("no picture helper off Linux ({})", socket.display()),
    ))
}

/// One exchange over the connection `connect` makes, all of it within `total` ([`WAIT`] later at
/// worst). A source outside its role's cap is refused without a connection.
pub fn ask<E: Exchange>(
    connect: impl FnOnce() -> io::Result<E>,
    role: Role,
    source: &[u8],
    total: Duration,
) -> Result<Vec<u8>, NoPicture> {
    if source.is_empty() || source.len() > role.limits().max_bytes {
        return Err(NoPicture::Refused(Why::Size(source.len())));
    }
    // Taken before the connection is made: waiting for that counts too.
    let end = Instant::now() + total;
    let mut conn = Bounded {
        conn: connect().map_err(|e| NoPicture::Unreachable(e.into()))?,
        end,
    };
    // Everything up to the source's last byte is the helper's availability, everything after it
    // is the picture's.
    hand_over(&mut conn, role, source).map_err(NoPicture::Unreachable)?;
    take_webp(&mut conn, role).map_err(NoPicture::Refused)
}

fn hand_over(conn: &mut Bounded<impl Exchange>, role: Role, source: &[u8]) -> Result<(), Why> {
    let request = Request {
        role,
        len: source.len(),
    };
    conn.send(&request.line())?;
    match Answer::parse(&conn.receive(MAX_HEADER)?, role)? {
        Answer::Ready => {}
        Answer::Refused(r) => return Err(Why::Word(r)),
        Answer::Webp(_) => return Err(WireError("a WebP before the source").into()),
    }
    for chunk in chunks(source) {
        conn.send(chunk)?;
    }
    Ok(())
}

fn take_webp(conn: &mut Bounded<impl Exchange>, role: Role) -> Result<Vec<u8>, Why> {
    let len = match Answer::parse(&conn.receive(MAX_HEADER)?, role)? {
        Answer::Webp(len) => len,
        Answer::Refused(r) => return Err(Why::Word(r)),
        Answer::Ready => return Err(WireError("ready twice").into()),
    };
    let mut body = Body::new(len);
    while !body.is_complete() {
        body.push(&conn.receive(body.next_len())?)?;
    }
    let webp = body.finish()?;
    if !webp_header_ok(&webp, role.limits().max_webp) {
        return Err(WireError("the body is not a WebP").into());
    }
    Ok(webp)
}

/// A connection whose exchange ends: no send or receive starts after `end`.
struct Bounded<E> {
    conn: E,
    end: Instant,
}

impl<E: Exchange> Bounded<E> {
    fn in_time(&self) -> Result<(), Why> {
        if Instant::now() >= self.end {
            return Err(Why::TooLong);
        }
        Ok(())
    }

    fn send(&mut self, message: &[u8]) -> Result<(), Why> {
        self.in_time()?;
        Ok(self.conn.send(message)?)
    }

    fn receive(&mut self, max: usize) -> Result<Vec<u8>, Why> {
        self.in_time()?;
        Ok(self.conn.receive(max)?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_seqpacket::body::CHUNK;
    use std::collections::VecDeque;

    const ICON: Role = Role::FlatpakIcon;

    /// A helper that answers what it is told, whatever it is sent. After its last answer it has
    /// closed the connection: an empty message.
    #[derive(Default)]
    struct Fake {
        answers: VecDeque<io::Result<Vec<u8>>>,
        /// It takes this many messages, then sends fail (it closed the connection).
        takes: Option<usize>,
        /// Each receive takes this long.
        slow: Duration,
        sent: Vec<Vec<u8>>,
    }

    impl Exchange for &mut Fake {
        fn send(&mut self, message: &[u8]) -> io::Result<()> {
            if self.takes == Some(self.sent.len()) {
                return Err(io::ErrorKind::BrokenPipe.into());
            }
            self.sent.push(message.to_vec());
            Ok(())
        }
        fn receive(&mut self, max: usize) -> io::Result<Vec<u8>> {
            std::thread::sleep(self.slow);
            let mut m = self.answers.pop_front().unwrap_or(Ok(Vec::new()))?;
            m.truncate(max + 1);
            Ok(m)
        }
    }

    fn fake(answers: Vec<io::Result<Vec<u8>>>) -> Fake {
        Fake {
            answers: answers.into(),
            ..Fake::default()
        }
    }

    fn line(s: &str) -> io::Result<Vec<u8>> {
        Ok(s.as_bytes().to_vec())
    }

    fn webp(n: usize) -> Vec<u8> {
        let mut b = vec![0u8; n];
        b[0..4].copy_from_slice(b"RIFF");
        b[4..8].copy_from_slice(&((n - 8) as u32).to_le_bytes());
        b[8..12].copy_from_slice(b"WEBP");
        b
    }

    fn run(f: &mut Fake, source: &[u8]) -> Result<Vec<u8>, NoPicture> {
        ask(|| Ok(f), ICON, source, TOTAL)
    }

    #[test]
    fn a_picture_goes_out_after_ready_and_its_webp_comes_back_whole() {
        let source = vec![5; CHUNK + 1];
        let want = webp(CHUNK + 9);
        let mut f = fake(vec![
            line("ready\n"),
            line(&format!("ok webp {}\n", want.len())),
            Ok(want[..CHUNK].to_vec()),
            Ok(want[CHUNK..].to_vec()),
        ]);
        assert_eq!(run(&mut f, &source).unwrap(), want);
        assert_eq!(
            f.sent[0],
            format!("flatpak-icon {}\n", source.len()).as_bytes()
        );
        assert_eq!(f.sent[1..].concat(), source);
        assert!(f.sent.iter().all(|m| m.len() <= CHUNK));
    }

    #[test]
    fn a_source_outside_its_cap_is_refused_without_a_connection() {
        for source in [vec![], vec![0; ICON.limits().max_bytes + 1]] {
            let got = ask(
                || -> io::Result<&mut Fake> { panic!("no connection") },
                ICON,
                &source,
                TOTAL,
            );
            assert!(matches!(got, Err(NoPicture::Refused(Why::Size(_)))));
        }
    }

    /// Until the whole source is sent nothing is said about the picture.
    #[test]
    fn a_helper_that_never_had_the_whole_source_is_unreachable() {
        let none = ask(
            || Err::<&mut Fake, _>(io::ErrorKind::NotFound.into()),
            ICON,
            &[1],
            TOTAL,
        );
        assert!(matches!(none, Err(NoPicture::Unreachable(Why::Io(_)))));
        for (what, answers) in [
            ("the connection limit, a unit that did not start", vec![]),
            ("another peer", vec![line("error not-the-peer\n")]),
            (
                "a request it does not know",
                vec![line("error bad-request\n")],
            ),
            ("off the wire", vec![line("hello\n")]),
            ("a WebP out of nothing", vec![line("ok webp 12\n")]),
            ("silent", vec![Err(io::ErrorKind::WouldBlock.into())]),
        ] {
            let mut f = fake(answers);
            let got = run(&mut f, &[1, 2, 3]);
            assert!(
                matches!(got, Err(NoPicture::Unreachable(_))),
                "{what}: {got:?}"
            );
            assert_eq!(f.sent.len(), 1, "{what}: the source is not sent");
        }
        // It went away between two chunks.
        let mut f = fake(vec![line("ready\n")]);
        f.takes = Some(2);
        assert!(matches!(
            run(&mut f, &vec![5; CHUNK + 1]),
            Err(NoPicture::Unreachable(Why::Io(_)))
        ));
    }

    /// From there on it is the picture's fault, whatever happens.
    #[test]
    fn a_helper_that_had_the_source_and_gives_no_webp_refuses_the_picture() {
        let over = ICON.limits().max_webp + 1;
        for (what, answers) in [
            ("crashed", vec![]),
            ("hung", vec![Err(io::ErrorKind::WouldBlock.into())]),
            ("refused it", vec![line("error bad-image\n")]),
            ("ready twice", vec![line("ready\n")]),
            ("too much", vec![line(&format!("ok webp {over}\n"))]),
            ("past its length", vec![line("ok webp 12\n"), Ok(webp(13))]),
            (
                "short, then crashed",
                vec![line("ok webp 13\n"), Ok(webp(12))],
            ),
            ("no WebP", vec![line("ok webp 12\n"), Ok(vec![0; 12])]),
        ] {
            let mut all = vec![line("ready\n")];
            all.extend(answers);
            let got = run(&mut fake(all), &[1, 2, 3]);
            assert!(matches!(got, Err(NoPicture::Refused(_))), "{what}: {got:?}");
        }
    }

    /// The wait for the connection is part of the total: a slow one leaves no time to ask in.
    #[test]
    fn a_slow_connection_counts_in_the_total() {
        let mut f = fake(vec![line("ready\n")]);
        let total = Duration::from_millis(20);
        let got = ask(
            || {
                std::thread::sleep(total * 2);
                Ok(&mut f)
            },
            ICON,
            &[1],
            total,
        );
        assert!(
            matches!(got, Err(NoPicture::Unreachable(Why::TooLong))),
            "{got:?}"
        );
        assert!(f.sent.is_empty());
    }

    /// A helper that drips one byte at a time never runs into [`WAIT`]; the total ends it.
    #[test]
    fn a_helper_that_drips_is_ended() {
        let want = webp(1000);
        let mut answers = vec![line("ready\n"), line("ok webp 1000\n")];
        answers.extend(want.iter().map(|b| Ok(vec![*b])));
        let mut f = fake(answers);
        f.slow = Duration::from_millis(5);
        let got = ask(|| Ok(&mut f), ICON, &[1], Duration::from_millis(200));
        assert!(
            matches!(got, Err(NoPicture::Refused(Why::TooLong))),
            "{got:?}"
        );
        assert!(!f.answers.is_empty(), "it stopped before the end");
    }
}
