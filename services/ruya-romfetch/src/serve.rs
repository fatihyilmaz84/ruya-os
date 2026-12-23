//! The helper's steps for one accepted connection, over an injected [`Session`], [`Fetch`] and
//! clock, so every step is tested on any host; `main.rs` has the Linux socket and the HTTPS
//! client.
//!
//! **The connection** ([`serve`], ADR-048 A35 points 1 and 2) is one `dat` request, or up to
//! `SESSION_REQUESTS` `art` requests strictly one after the other, over which the client keeps its
//! one HTTPS connection. No new request is taken `SESSION_TIME` after the connection began or
//! after `SESSION_IDLE` without one. A `dat` after an `art` is refused, so a process that decoded an
//! image never answers with an identification table; after a `dat` and after any request the
//! grammar refuses, the connection is closed.
//!
//! **Each request:**
//! 1. The peer must be `ruya-gamedata` (`SO_PEERCRED` uid equal to `PEER_USER`'s; root is
//!    refused too): otherwise the answer is `error not-the-peer` and the request is not read.
//! 2. One request message, at most `MAX_REQUEST` bytes and no descriptor, of the request grammar
//!    (`ruya_romfetch_wire::request`); otherwise its refusal word.
//! 3. One GET of the request's URL ([`crate::url::url_of`]) with its kind's cap: [`MAX_DAT_BYTES`]
//!    for a dat, `ruya_play_art::THUMBNAIL_MAX_BYTES` for an image. An image's body that is a git
//!    symlink (libretro-thumbnails links a "(Disc 1)" title to the set's file, and GitHub serves
//!    the link's text) is followed once, in the same folder ([`follow_symlink`], RUY-1854).
//! 4. A dat is parsed into the bounded table ([`crate::dat::parse`]) and its encoding is the
//!    body; an image is vetted in-process (`ruya_play_art::vet_thumbnail`) and its canonical WebP
//!    is the body. The reply is the header and the body in chunks (`ruya_romfetch_wire::reply`).
//!
//! Whether artwork may be fetched at all is `ruya-gamedata`'s rule (ADR-048 A14 point 4: with
//! artwork off nothing is fetched): it does not connect here then. This helper answers every
//! valid request of its one peer.
//!
//! The journal gets one line per request ([`describe`]): its verb, system and the outcome, never
//! a title.

use std::io;
use std::time::{Duration, Instant};

use ruya_romfetch_wire::reply::{encode_header, Header, Refusal, MAX_WEBP};
use ruya_romfetch_wire::request::{Request, RequestError, MAX_REQUEST};
use ruya_romfetch_wire::table;
use ruya_romfetch_wire::{SESSION_IDLE, SESSION_REQUESTS, SESSION_TIME};
use ruya_seqpacket::serve::{Connection, Message, Session};
use ruya_systems::Systems;

use crate::dat::{self, MAX_DAT_BYTES};
use crate::fetch::{Fetch, FetchError};
use crate::url::{sibling_url, symlink_name, url_of};

/// The time now (`Instant::now`; a fake in tests).
pub type Clock<'a> = &'a dyn Fn() -> Instant;

/// What one request got.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Served {
    Refused {
        /// The request's verb and system, when it parsed.
        what: Option<String>,
        refusal: Refusal,
        /// Why, for the journal: the fetch's or the vetting's own reason.
        detail: Option<String>,
    },
    Table {
        what: String,
        rows: usize,
        duplicates: usize,
        invalid: usize,
        bytes: usize,
    },
    Webp {
        what: String,
        bytes: usize,
        /// How long its vetting took.
        vetted: Duration,
    },
}

/// The request's verb and system, for the journal (never the title).
fn what(request: &Request) -> String {
    match request {
        Request::Dat { system, .. } => format!("dat {}", system.id),
        Request::Art { system, kind, .. } => format!("art {} {}", system.id, kind.as_str()),
    }
}

/// The refusal word of a fetch error.
pub fn refusal_of(e: &FetchError) -> Refusal {
    match e {
        FetchError::NotFound => Refusal::NotFound,
        FetchError::Timeout => Refusal::Timeout,
        FetchError::Unreachable => Refusal::Unreachable,
        FetchError::NotHttps | FetchError::OffList => Refusal::Failed,
        FetchError::Status(403 | 429 | 500..=599) => Refusal::TryLater,
        FetchError::Redirect(_)
        | FetchError::Status(_)
        | FetchError::ContentEncoding
        | FetchError::TooLarge
        | FetchError::Short
        | FetchError::Malformed => Refusal::BadAnswer,
    }
}

/// Who asks and what the helper answers from.
pub struct Helper<'a, F: Fetch> {
    /// The uid of `PEER_USER` (`None` when there is no such user: then every peer is refused).
    pub peer: Option<u32>,
    /// systems.toml (`None` when it could not be read: every request then fails).
    pub systems: Option<&'a Systems>,
    pub fetch: &'a F,
    pub clock: Clock<'a>,
}

/// One connection, all its requests (module docs); `log` is told of each.
pub fn serve<C: Session>(
    conn: &mut C,
    helper: &Helper<'_, impl Fetch>,
    log: &mut dyn FnMut(&Served),
) -> io::Result<()> {
    let began = (helper.clock)();
    for n in 0..SESSION_REQUESTS {
        // The peer first, for every request: nothing of another's is read.
        if !conn.peer_is(helper.peer) {
            log(&refuse(conn, None, Refusal::NotThePeer, None)?);
            return Ok(());
        }
        let open = SESSION_TIME.saturating_sub((helper.clock)().duration_since(began));
        let Some(message) = conn.receive_within(MAX_REQUEST, open.min(SESSION_IDLE))? else {
            return Ok(());
        };
        // The peer closed the connection (a request has at least its line feed).
        if message.data.is_empty() {
            return Ok(());
        }
        let request = match parse(message, helper.systems, n == 0) {
            Ok(request) => request,
            Err((refusal, detail)) => {
                log(&refuse(conn, None, refusal, detail.map(str::to_owned))?);
                return Ok(());
            }
        };
        log(&answer(conn, &request, helper)?);
        if matches!(request, Request::Dat { .. }) {
            return Ok(());
        }
    }
    Ok(())
}

/// The request of a message, or the refusal that ends the connection.
fn parse(
    message: Message,
    systems: Option<&Systems>,
    first: bool,
) -> Result<Request, (Refusal, Option<&'static str>)> {
    let bad_request = Refusal::Request(RequestError::BadRequest);
    let line = message.plain().ok_or((bad_request, None))?;
    let systems = systems.ok_or((Refusal::Failed, Some("systems.toml is unreadable")))?;
    match Request::parse(&line, systems) {
        Ok(Request::Dat { .. }) if !first => Err((bad_request, Some("a dat after an art"))),
        Ok(request) => Ok(request),
        Err(e) => Err((Refusal::Request(e), None)),
    }
}

/// One request's answer: the download within its own budget, then its table or its vetted image.
fn answer<C: Connection>(
    conn: &mut C,
    request: &Request,
    helper: &Helper<'_, impl Fetch>,
) -> io::Result<Served> {
    let (fetch, clock) = (helper.fetch, helper.clock);
    let what = what(request);
    let cap = match request {
        Request::Dat { .. } => MAX_DAT_BYTES,
        Request::Art { .. } => ruya_play_art::THUMBNAIL_MAX_BYTES as usize,
    };
    let url = url_of(request);
    let deadline = Deadline::new(fetch.budget(), clock);
    let mut body = match fetch.get(&url, cap, deadline.left()) {
        Ok(b) => b,
        Err(e) => return refuse(conn, Some(what), refusal_of(&e), Some(e.to_string())),
    };
    if matches!(request, Request::Art { .. }) {
        body = match follow_symlink(fetch, &deadline, &url, body, cap) {
            Ok(b) => b,
            Err(e) => {
                let detail = format!("the symlink's target: {e}");
                return refuse(conn, Some(what), refusal_of(&e), Some(detail));
            }
        };
    }
    match request {
        Request::Dat { .. } => match dat::parse(&body) {
            Ok(parsed) => {
                drop(body);
                let bytes = table::encode(&parsed.table);
                conn.send_with_body(&encode_header(Header::Table(bytes.len())), &bytes)?;
                Ok(Served::Table {
                    what,
                    rows: parsed.table.len(),
                    duplicates: parsed.duplicates,
                    invalid: parsed.invalid,
                    bytes: bytes.len(),
                })
            }
            Err(e) => refuse(conn, Some(what), Refusal::BadDat, Some(e.to_string())),
        },
        Request::Art { .. } => {
            let vetting = clock();
            let vetted = ruya_play_art::vet_thumbnail(&body);
            let took = clock().duration_since(vetting);
            match vetted {
                Ok(webp) if webp.len() <= MAX_WEBP => {
                    conn.send_with_body(&encode_header(Header::Webp(webp.len())), &webp)?;
                    Ok(Served::Webp {
                        what,
                        bytes: webp.len(),
                        vetted: took,
                    })
                }
                Ok(webp) => refuse(
                    conn,
                    Some(what),
                    Refusal::BadImage,
                    Some(format!("its WebP is {} bytes, over {MAX_WEBP}", webp.len())),
                ),
                Err(r) => refuse(conn, Some(what), Refusal::BadImage, Some(r.code.into())),
            }
        }
    }
}

/// A thumbnail's body that is a git symlink to a file of the same folder (`crate::url::symlink_name`)
/// is replaced by that file, fetched once with the same cap, the same client (host list, https,
/// timeouts) and no further hop: a second link is handed on as it is and the vetting refuses it.
/// The two GETs share the request's one [`Deadline`]: the second gets what is left, and none is
/// made (a `timeout`) once it is spent. Any other body is returned untouched.
fn follow_symlink(
    fetch: &impl Fetch,
    deadline: &Deadline<'_>,
    url: &str,
    body: Vec<u8>,
    cap: usize,
) -> Result<Vec<u8>, FetchError> {
    match symlink_name(&body) {
        Some(name) => match deadline.left() {
            left if left.is_zero() => Err(FetchError::Timeout),
            left => fetch.get(&sibling_url(url, name), cap, left),
        },
        None => Ok(body),
    }
}

/// The one deadline of a request: its GETs share the fetch's budget, each gets what is left.
struct Deadline<'a> {
    started: Instant,
    budget: Duration,
    clock: Clock<'a>,
}

impl Deadline<'_> {
    fn new(budget: Duration, clock: Clock<'_>) -> Deadline<'_> {
        Deadline {
            started: clock(),
            budget,
            clock,
        }
    }

    /// The budget less the time since the request began (zero once it is spent).
    fn left(&self) -> Duration {
        self.budget
            .saturating_sub((self.clock)().duration_since(self.started))
    }
}

fn refuse<C: Connection>(
    conn: &mut C,
    what: Option<String>,
    refusal: Refusal,
    detail: Option<String>,
) -> io::Result<Served> {
    conn.send(&encode_header(Header::Refused(refusal)))?;
    Ok(Served::Refused {
        what,
        refusal,
        detail,
    })
}

/// The journal line: the verb, the system, the outcome and counts; never a title.
pub fn describe(served: &Served) -> String {
    match served {
        Served::Refused {
            what,
            refusal,
            detail,
        } => {
            let mut line = format!("refused: {refusal}");
            if let Some(w) = what {
                line = format!("{w}: {line}");
            }
            if let Some(d) = detail {
                line.push_str(&format!(" ({d})"));
            }
            line
        }
        Served::Table {
            what,
            rows,
            duplicates,
            invalid,
            bytes,
        } => format!(
            "{what}: table of {rows} rows ({duplicates} duplicates, {invalid} invalid dropped), {bytes} bytes"
        ),
        Served::Webp {
            what,
            bytes,
            vetted,
        } => format!(
            "{what}: webp of {bytes} bytes, vetted in {} ms",
            vetted.as_millis()
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_romfetch_wire::reply::decode_header;
    use ruya_seqpacket::body::{webp_header_ok, CHUNK};
    use std::cell::{Cell, RefCell};
    use std::collections::VecDeque;

    const PEER: u32 = 977;

    fn systems() -> Systems {
        Systems::parse(
            r#"
[[system]]
id = "nes"
name = "Nintendo Entertainment System"
libretro = "Nintendo - Nintendo Entertainment System"
dat = "no-intro"

[[system]]
id = "chip8"
name = "CHIP-8"
libretro = "CHIP-8"
"#,
        )
        .unwrap()
    }

    /// The time a test lets pass.
    struct Now(Cell<Instant>);

    impl Now {
        fn new() -> Now {
            Now(Cell::new(Instant::now()))
        }
        fn pass(&self, time: Duration) {
            self.0.set(self.0.get() + time);
        }
    }

    struct Fake<'a> {
        uid: Option<u32>,
        /// Each request and how long after the wait for it began it comes; then the end.
        requests: VecDeque<(Duration, Message)>,
        /// The clock the waits move.
        now: Option<&'a Now>,
        /// How long the helper would wait, per wait.
        waits: Vec<Duration>,
        sent: Vec<Vec<u8>>,
        /// How many times the peer still is `uid`; then it is another.
        peers: Cell<usize>,
    }

    impl<'a> Fake<'a> {
        fn new(uid: Option<u32>, data: &[u8]) -> Fake<'a> {
            Fake::session(uid, &[(Duration::ZERO, data)])
        }

        fn session(uid: Option<u32>, requests: &[(Duration, &[u8])]) -> Fake<'a> {
            let message = |data: &[u8]| Message {
                data: data.to_vec(),
                ..Message::default()
            };
            Fake {
                uid,
                requests: requests.iter().map(|(t, d)| (*t, message(d))).collect(),
                now: None,
                waits: Vec::new(),
                sent: Vec::new(),
                peers: Cell::new(usize::MAX),
            }
        }

        /// The replies as the client reads them: each header and its reassembled body.
        fn replies(&self) -> Vec<(Header, Option<Vec<u8>>)> {
            let mut sent = self.sent.iter();
            let mut replies = Vec::new();
            while let Some(header) = sent.next() {
                let header = decode_header(header).expect("a header");
                let body = header.body().map(|mut b| {
                    while !b.is_complete() {
                        let m = sent.next().expect("the whole body");
                        assert!(m.len() <= CHUNK);
                        b.push(m).expect("a chunk");
                    }
                    b.finish().expect("the whole body")
                });
                replies.push((header, body));
            }
            replies
        }

        /// The one reply, nothing after it.
        fn reply(&self) -> (Header, Option<Vec<u8>>) {
            let mut replies = self.replies();
            assert_eq!(replies.len(), 1);
            replies.remove(0)
        }
    }

    impl Connection for Fake<'_> {
        fn peer_uid(&self) -> Option<u32> {
            let left = self.peers.get();
            self.peers.set(left.saturating_sub(1));
            if left == 0 {
                Some(0)
            } else {
                self.uid
            }
        }
        fn receive(&mut self, _max: usize) -> io::Result<Message> {
            unreachable!("the helper never waits without an end")
        }
        fn send(&mut self, m: &[u8]) -> io::Result<()> {
            self.sent.push(m.to_vec());
            Ok(())
        }
    }

    impl Session for Fake<'_> {
        fn receive_within(&mut self, max: usize, within: Duration) -> io::Result<Option<Message>> {
            assert_eq!(max, MAX_REQUEST);
            self.waits.push(within);
            let pass = |time| self.now.iter().for_each(|now| now.pass(time));
            match self.requests.pop_front() {
                None => Ok(Some(Message::default())),
                Some((after, _)) if after >= within => {
                    pass(within);
                    Ok(None)
                }
                Some((after, message)) => {
                    pass(after);
                    Ok(Some(message))
                }
            }
        }
    }

    /// What each request of the connection got, with time moved by `now`.
    fn serve_at(
        c: &mut Fake,
        systems: Option<&Systems>,
        fetch: &impl Fetch,
        now: &Now,
    ) -> Vec<Served> {
        serve_as(c, Some(PEER), systems, fetch, now)
    }

    fn serve_as(
        c: &mut Fake,
        peer: Option<u32>,
        systems: Option<&Systems>,
        fetch: &impl Fetch,
        now: &Now,
    ) -> Vec<Served> {
        let clock = || now.0.get();
        let helper = Helper {
            peer,
            systems,
            fetch,
            clock: &clock,
        };
        let mut served = Vec::new();
        serve(c, &helper, &mut |s| served.push(s.clone())).unwrap();
        served
    }

    /// What the connection's one request got.
    fn serve_one(
        c: &mut Fake,
        peer: Option<u32>,
        systems: Option<&Systems>,
        fetch: &impl Fetch,
    ) -> Served {
        let mut served = serve_as(c, peer, systems, fetch, &Now::new());
        assert_eq!(served.len(), 1);
        served.remove(0)
    }

    /// A fetch that answers one canned result and records the URLs and caps it was asked.
    struct Canned {
        answer: Result<Vec<u8>, FetchError>,
        asked: RefCell<Vec<(String, usize)>>,
    }

    impl Canned {
        fn new(answer: Result<Vec<u8>, FetchError>) -> Canned {
            Canned {
                answer,
                asked: RefCell::new(Vec::new()),
            }
        }
    }

    impl Fetch for Canned {
        fn budget(&self) -> Duration {
            Duration::from_secs(120)
        }
        fn get(&self, url: &str, cap: usize, _within: Duration) -> Result<Vec<u8>, FetchError> {
            self.asked.borrow_mut().push((url.to_owned(), cap));
            self.answer.clone()
        }
    }

    fn dat(games: usize) -> Vec<u8> {
        let mut s = String::from("clrmamepro (\n\tname \"t\"\n)\n");
        for i in 0..games {
            s.push_str(&format!(
                "game (\n\tname \"Game {i} (World)\"\n\trom ( name \"g{i}.nes\" size 1 crc {i:08X} sha1 {i:040x} )\n)\n"
            ));
        }
        s.into_bytes()
    }

    /// A small PNG (the image crate's encoder, as ruya-play-art's own fixtures).
    fn png() -> Vec<u8> {
        use image::ImageEncoder;
        let (w, h) = (40u32, 30u32);
        let px: Vec<u8> = (0..w * h * 3).map(|i| (i % 251) as u8).collect();
        let mut out = Vec::new();
        image::codecs::png::PngEncoder::new(&mut out)
            .write_image(&px, w, h, image::ExtendedColorType::Rgb8)
            .unwrap();
        out
    }

    #[test]
    fn a_peer_that_is_not_gamedata_is_refused_before_anything_is_read() {
        for uid in [Some(0), Some(1000), None] {
            let mut c = Fake::new(uid, b"dat nes\n");
            let fetch = Canned::new(Ok(dat(1)));
            let served = serve_one(&mut c, Some(PEER), Some(&systems()), &fetch);
            assert!(
                matches!(
                    served,
                    Served::Refused {
                        refusal: Refusal::NotThePeer,
                        ..
                    }
                ),
                "{uid:?}"
            );
            assert!(c.waits.is_empty(), "the request is not even received");
            assert!(fetch.asked.borrow().is_empty(), "nothing is fetched");
            assert_eq!(c.reply(), (Header::Refused(Refusal::NotThePeer), None));
        }
        // No such user: nobody is the peer.
        let mut c = Fake::new(Some(PEER), b"dat nes\n");
        let served = serve_one(&mut c, None, Some(&systems()), &Canned::new(Ok(dat(1))));
        assert_eq!(describe(&served), "refused: not-the-peer");
    }

    #[test]
    fn a_request_off_its_grammar_or_with_a_descriptor_fetches_nothing() {
        for (data, fds, truncated, want) in [
            (&b"dat nes"[..], 0, false, RequestError::BadRequest),
            (b"dat nes\n", 1, false, RequestError::BadRequest),
            (b"dat nes\n", 0, true, RequestError::BadRequest),
            (b"dat n64\n", 0, false, RequestError::UnknownSystem),
            (b"dat chip8\n", 0, false, RequestError::NoDat),
            (b"art nes boxart a\x07b\n", 0, false, RequestError::BadTitle),
        ] {
            let mut c = Fake::new(Some(PEER), data);
            c.requests[0].1.fds = fds;
            c.requests[0].1.truncated = truncated;
            let fetch = Canned::new(Ok(dat(1)));
            serve_one(&mut c, Some(PEER), Some(&systems()), &fetch);
            assert_eq!(c.reply(), (Header::Refused(Refusal::Request(want)), None));
            assert!(fetch.asked.borrow().is_empty());
        }
        // systems.toml unreadable: every request fails, nothing is fetched.
        let mut c = Fake::new(Some(PEER), b"dat nes\n");
        let fetch = Canned::new(Ok(dat(1)));
        let served = serve_one(&mut c, Some(PEER), None, &fetch);
        assert_eq!(c.reply(), (Header::Refused(Refusal::Failed), None));
        assert!(fetch.asked.borrow().is_empty());
        assert_eq!(
            describe(&served),
            "refused: failed (systems.toml is unreadable)"
        );
    }

    #[test]
    fn a_dat_comes_back_as_its_table_in_chunks() {
        let mut c = Fake::new(Some(PEER), b"dat nes\n");
        // Enough games that the table takes more than one chunk.
        let fetch = Canned::new(Ok(dat(2_000)));
        let served = serve_one(&mut c, Some(PEER), Some(&systems()), &fetch);
        assert_eq!(
            fetch.asked.borrow().as_slice(),
            [(
                "https://raw.githubusercontent.com/libretro/libretro-database/master/metadat/no-intro/Nintendo%20-%20Nintendo%20Entertainment%20System.dat".to_owned(),
                MAX_DAT_BYTES
            )]
        );
        let (header, body) = c.reply();
        assert!(matches!(header, Header::Table(n) if n > CHUNK));
        assert!(c.sent.len() > 2);
        let table = table::decode(&body.unwrap()).expect("gamedata's decoder takes it");
        assert_eq!(table.len(), 2_000);
        assert!(describe(&served)
            .starts_with("dat nes: table of 2000 rows (0 duplicates, 0 invalid dropped), "));
    }

    #[test]
    fn an_image_comes_back_vetted_as_webp() {
        let mut c = Fake::new(Some(PEER), b"art nes boxart Some Game (USA)\n");
        let fetch = Canned::new(Ok(png()));
        let served = serve_one(&mut c, Some(PEER), Some(&systems()), &fetch);
        let (url, cap) = fetch.asked.borrow()[0].clone();
        assert!(
            url.ends_with("/Named_Boxarts/Some%20Game%20%28USA%29.png"),
            "{url}"
        );
        assert_eq!(cap, ruya_play_art::THUMBNAIL_MAX_BYTES as usize);
        let (header, body) = c.reply();
        let body = body.unwrap();
        assert_eq!(header, Header::Webp(body.len()));
        assert!(webp_header_ok(&body, MAX_WEBP));
        // The journal has the verb, the system and the kind, never the title.
        let line = describe(&served);
        assert!(line.starts_with("art nes boxart: webp of "), "{line}");
        assert!(!line.contains("Some Game"));
    }

    #[test]
    fn a_bad_dat_or_image_is_refused_and_nothing_else_is_sent() {
        let mut c = Fake::new(Some(PEER), b"dat nes\n");
        serve_one(
            &mut c,
            Some(PEER),
            Some(&systems()),
            &Canned::new(Ok(b"game (".to_vec())),
        );
        assert_eq!(c.reply(), (Header::Refused(Refusal::BadDat), None));
        // A JPEG behind a .png URL, and bytes that are no image at all.
        for bytes in [b"\xff\xd8\xff\xe0 not really".to_vec(), b"<html>".to_vec()] {
            let mut c = Fake::new(Some(PEER), b"art nes snap T\n");
            let served = serve_one(
                &mut c,
                Some(PEER),
                Some(&systems()),
                &Canned::new(Ok(bytes)),
            );
            assert_eq!(c.reply(), (Header::Refused(Refusal::BadImage), None));
            assert!(describe(&served).starts_with("art nes snap: refused: bad-image (art."));
        }
    }

    /// A fetch that answers per URL (an unlisted one is 404) after `delay` and records every URL,
    /// cap and the time it was given.
    struct Routes {
        files: Vec<(String, Vec<u8>)>,
        asked: RefCell<Vec<(String, usize)>>,
        within: RefCell<Vec<Duration>>,
        budget: Duration,
        delay: Duration,
        now: Now,
    }

    impl Fetch for Routes {
        fn budget(&self) -> Duration {
            self.budget
        }
        fn get(&self, url: &str, cap: usize, within: Duration) -> Result<Vec<u8>, FetchError> {
            self.asked.borrow_mut().push((url.to_owned(), cap));
            self.within.borrow_mut().push(within);
            self.now.pass(self.delay);
            self.files
                .iter()
                .find(|(u, _)| u == url)
                .map(|(_, b)| b.clone())
                .ok_or(FetchError::NotFound)
        }
    }

    const PSX: &str = "https://raw.githubusercontent.com/libretro-thumbnails/Sony_-_PlayStation/master/Named_Boxarts/";

    fn psx_routes(files: &[(&str, Vec<u8>)]) -> Routes {
        Routes {
            files: files
                .iter()
                .map(|(name, body)| (format!("{PSX}{name}"), body.clone()))
                .collect(),
            asked: RefCell::new(Vec::new()),
            within: RefCell::new(Vec::new()),
            budget: Duration::from_secs(120),
            delay: Duration::ZERO,
            now: Now::new(),
        }
    }

    fn serve_psx_disc_1(fetch: &Routes) -> (Fake<'static>, Served) {
        let systems = Systems::parse(
            "[[system]]\nid = \"psx\"\nname = \"PlayStation\"\nlibretro = \"Sony - PlayStation\"\ndat = \"redump\"\n",
        )
        .unwrap();
        let mut c = Fake::new(
            Some(PEER),
            b"art psx boxart Final Fantasy VII (USA) (Disc 1)\n",
        );
        let mut served = serve_at(&mut c, Some(&systems), fetch, &fetch.now);
        assert_eq!(served.len(), 1);
        (c, served.remove(0))
    }

    const DISC_1: &str = "Final%20Fantasy%20VII%20%28USA%29%20%28Disc%201%29.png";
    const SET: &str = "Final%20Fantasy%20VII%20%28USA%29.png";

    /// RUY-1854: the Disc 1 file of libretro-thumbnails is a git symlink, served as its 27 bytes of
    /// text with status 200.
    #[test]
    fn a_symlink_to_the_sets_file_is_followed_once() {
        let fetch = psx_routes(&[
            (DISC_1, b"Final Fantasy VII (USA).png".to_vec()),
            (SET, png()),
        ]);
        let (c, served) = serve_psx_disc_1(&fetch);
        let cap = ruya_play_art::THUMBNAIL_MAX_BYTES as usize;
        assert_eq!(
            fetch.asked.borrow().as_slice(),
            [
                (format!("{PSX}{DISC_1}"), cap),
                (format!("{PSX}{SET}"), cap)
            ]
        );
        let (header, body) = c.reply();
        let body = body.unwrap();
        assert_eq!(header, Header::Webp(body.len()));
        assert!(webp_header_ok(&body, MAX_WEBP));
        assert_eq!(
            describe(&served),
            format!(
                "art psx boxart: webp of {} bytes, vetted in 0 ms",
                body.len()
            )
        );
    }

    /// RUY-1854, round 2: the two GETs of a followed link share the request's one budget, so the
    /// helper never outlasts `ruya-gamedata`'s wait and the unit's `RuntimeMaxSec`.
    #[test]
    fn the_link_and_its_target_share_one_budget() {
        let mut fetch = psx_routes(&[
            (DISC_1, b"Final Fantasy VII (USA).png".to_vec()),
            (SET, png()),
        ]);
        fetch.budget = Duration::from_secs(60);
        fetch.delay = Duration::from_secs(50);
        let (c, _) = serve_psx_disc_1(&fetch);
        assert!(matches!(c.reply().0, Header::Webp(_)));
        let within = fetch.within.borrow();
        // The first GET took the delay: the second has the budget less that.
        assert_eq!(*within, [fetch.budget, fetch.budget - fetch.delay]);
    }

    #[test]
    fn a_spent_budget_is_a_timeout_without_the_second_get() {
        let mut fetch = psx_routes(&[
            (DISC_1, b"Final Fantasy VII (USA).png".to_vec()),
            (SET, png()),
        ]);
        fetch.budget = Duration::from_secs(30);
        fetch.delay = Duration::from_secs(60);
        let (c, served) = serve_psx_disc_1(&fetch);
        assert_eq!(fetch.asked.borrow().len(), 1, "the target is never asked");
        assert_eq!(c.reply(), (Header::Refused(Refusal::Timeout), None));
        assert_eq!(
            describe(&served),
            "art psx boxart: refused: timeout (the symlink's target: a timeout)"
        );
    }

    #[test]
    fn a_real_image_is_not_looked_at_for_a_link() {
        let fetch = psx_routes(&[(DISC_1, png())]);
        let (c, _) = serve_psx_disc_1(&fetch);
        assert_eq!(fetch.asked.borrow().len(), 1);
        assert!(matches!(c.reply().0, Header::Webp(_)));
    }

    #[test]
    fn a_second_link_is_not_followed() {
        let fetch = psx_routes(&[
            (DISC_1, b"Final Fantasy VII (USA).png".to_vec()),
            (SET, b"Final Fantasy VII (USA) (Rev 1).png".to_vec()),
            (
                "Final%20Fantasy%20VII%20%28USA%29%20%28Rev%201%29.png",
                png(),
            ),
        ]);
        let (c, served) = serve_psx_disc_1(&fetch);
        assert_eq!(fetch.asked.borrow().len(), 2, "one hop, not two");
        assert_eq!(c.reply(), (Header::Refused(Refusal::BadImage), None));
        assert!(describe(&served).starts_with("art psx boxart: refused: bad-image (art."));
        // A link to itself is the same refusal, not a loop.
        let fetch = psx_routes(&[(DISC_1, b"Final Fantasy VII (USA) (Disc 1).png".to_vec())]);
        let (c, _) = serve_psx_disc_1(&fetch);
        assert_eq!(fetch.asked.borrow().len(), 2);
        assert_eq!(c.reply(), (Header::Refused(Refusal::BadImage), None));
    }

    #[test]
    fn a_body_that_leaves_the_folder_or_the_ascii_is_not_followed() {
        for text in [
            "../Other_System/Final Fantasy VII (USA).png",
            "Named_Snaps/Final Fantasy VII (USA).png",
            "..\\x.png",
            "Final Fantasy VII (USA).png\n",
            "Pok\u{e9}mon.png",
            "Final Fantasy VII (USA).jpg",
        ] {
            let fetch = psx_routes(&[(DISC_1, text.as_bytes().to_vec()), (SET, png())]);
            let (c, _) = serve_psx_disc_1(&fetch);
            assert_eq!(fetch.asked.borrow().len(), 1, "{text:?}");
            assert_eq!(c.reply(), (Header::Refused(Refusal::BadImage), None));
        }
    }

    #[test]
    fn a_link_to_a_missing_file_is_not_found() {
        let fetch = psx_routes(&[(DISC_1, b"Final Fantasy VII (USA).png".to_vec())]);
        let (c, served) = serve_psx_disc_1(&fetch);
        assert_eq!(fetch.asked.borrow().len(), 2);
        assert_eq!(c.reply(), (Header::Refused(Refusal::NotFound), None));
        assert_eq!(
            describe(&served),
            "art psx boxart: refused: not-found (the symlink's target: not found)"
        );
    }

    #[test]
    fn every_fetch_error_has_its_word() {
        for (e, want) in [
            (FetchError::NotFound, Refusal::NotFound),
            (FetchError::Timeout, Refusal::Timeout),
            (FetchError::Unreachable, Refusal::Unreachable),
            (FetchError::OffList, Refusal::Failed),
            (FetchError::NotHttps, Refusal::Failed),
            (FetchError::Redirect(301), Refusal::BadAnswer),
            (FetchError::Status(403), Refusal::TryLater),
            (FetchError::Status(429), Refusal::TryLater),
            (FetchError::Status(500), Refusal::TryLater),
            (FetchError::Status(503), Refusal::TryLater),
            (FetchError::Status(410), Refusal::BadAnswer),
            (FetchError::ContentEncoding, Refusal::BadAnswer),
            (FetchError::TooLarge, Refusal::BadAnswer),
            (FetchError::Short, Refusal::BadAnswer),
            (FetchError::Malformed, Refusal::BadAnswer),
        ] {
            let mut c = Fake::new(Some(PEER), b"art nes title T\n");
            let served = serve_one(
                &mut c,
                Some(PEER),
                Some(&systems()),
                &Canned::new(Err(e.clone())),
            );
            assert_eq!(c.reply(), (Header::Refused(want), None), "{e:?}");
            assert_eq!(
                describe(&served),
                format!("art nes title: refused: {want} ({e})")
            );
        }
    }

    const ART: &[u8] = b"art nes boxart T\n";
    const NO_WAIT: Duration = Duration::ZERO;

    /// RUY-1442: a session is `art` requests one after the other, each answered whole, a refused
    /// picture among them; the peer's end closes it without a word.
    #[test]
    fn a_session_answers_each_art_request_in_turn() {
        let mut c = Fake::session(
            Some(PEER),
            &[
                (NO_WAIT, ART),
                (NO_WAIT, b"art nes snap T\n"),
                (NO_WAIT, ART),
            ],
        );
        let served = serve_at(
            &mut c,
            Some(&systems()),
            &Canned::new(Ok(png())),
            &Now::new(),
        );
        assert_eq!(served.len(), 3);
        let replies = c.replies();
        assert_eq!(replies.len(), 3);
        assert!(replies.iter().all(|(h, _)| matches!(h, Header::Webp(_))));
        let mut c = Fake::session(Some(PEER), &[(NO_WAIT, ART), (NO_WAIT, ART)]);
        let missing = Canned::new(Err(FetchError::NotFound));
        serve_at(&mut c, Some(&systems()), &missing, &Now::new());
        let refused = (Header::Refused(Refusal::NotFound), None);
        assert_eq!(c.replies(), [refused.clone(), refused]);
    }

    /// RUY-1442 criterion: the peer is checked for every request of a session. One that is not the
    /// peer any more is refused, its request not read, the connection closed.
    #[test]
    fn the_peer_is_checked_for_every_request() {
        let mut c = Fake::session(Some(PEER), &[(NO_WAIT, ART), (NO_WAIT, ART)]);
        c.peers = Cell::new(1);
        let fetch = Canned::new(Ok(png()));
        serve_at(&mut c, Some(&systems()), &fetch, &Now::new());
        let replies = c.replies();
        assert_eq!(replies.len(), 2);
        assert!(matches!(replies[0].0, Header::Webp(_)));
        assert_eq!(replies[1], (Header::Refused(Refusal::NotThePeer), None));
        assert_eq!(c.requests.len(), 1, "the second request is not read");
        assert_eq!((c.waits.len(), fetch.asked.borrow().len()), (1, 1));
    }

    /// RUY-1442 criterion: the helper closes after 64 requests, after 30 s and after 10 s idle.
    #[test]
    fn a_session_ends_at_each_of_its_limits() {
        let requests = |n: usize, after: u64| vec![(Duration::from_secs(after), ART); n];
        let run = |requests: &[(Duration, &[u8])], took: u64| {
            let mut fetch = psx_routes(&[]);
            fetch.delay = Duration::from_secs(took);
            let mut c = Fake::session(Some(PEER), requests);
            // The waits and the fetches move one clock.
            c.now = Some(&fetch.now);
            let served = serve_at(&mut c, Some(&systems()), &fetch, &fetch.now).len();
            (served, c.waits.last().copied(), c.requests.len())
        };
        // 64: the 65th is not even waited for.
        let (served, _, left) = run(&requests(65, 0), 0);
        assert_eq!((served, left), (SESSION_REQUESTS, 1));
        // 10 s without a request.
        assert_eq!(run(&requests(2, 9), 0).0, 2);
        let (served, wait, _) = run(&[(NO_WAIT, ART), (Duration::from_secs(10), ART)], 0);
        assert_eq!((served, wait), (1, Some(SESSION_IDLE)));
        // 30 s since the connection began: 7 s per request, the last one taken at 28 s; then the
        // wait is what is left, and none once nothing is.
        let (served, wait, _) = run(&requests(9, 0), 7);
        assert_eq!((served, wait), (5, Some(Duration::ZERO)));
        let (served, wait, _) = run(&[(NO_WAIT, ART), (Duration::from_secs(5), ART)], 25);
        assert_eq!((served, wait), (1, Some(Duration::from_secs(5))));
    }

    /// RUY-1442 criterion: a `dat` is the only request of its connection: nothing is taken after
    /// it, and after an `art` it is refused, fetching nothing. A request off the grammar ends the
    /// session too.
    #[test]
    fn a_dat_shares_its_connection_with_nothing() {
        let mut c = Fake::session(Some(PEER), &[(NO_WAIT, b"dat nes\n"), (NO_WAIT, ART)]);
        let fetch = Canned::new(Ok(dat(1)));
        serve_at(&mut c, Some(&systems()), &fetch, &Now::new());
        assert!(matches!(c.reply().0, Header::Table(_)));
        assert_eq!(c.requests.len(), 1, "the next request is not read");
        for bad in [&b"dat nes\n"[..], b"art nes\n"] {
            let requests = [(NO_WAIT, ART), (NO_WAIT, bad), (NO_WAIT, ART)];
            let mut c = Fake::session(Some(PEER), &requests);
            let fetch = Canned::new(Ok(png()));
            serve_at(&mut c, Some(&systems()), &fetch, &Now::new());
            let refused = Header::Refused(Refusal::Request(RequestError::BadRequest));
            let replies = c.replies();
            assert_eq!(replies.len(), 2);
            assert_eq!(replies[1], (refused, None));
            assert_eq!(fetch.asked.borrow().len(), 1, "nothing fetched for it");
            assert_eq!(c.requests.len(), 1, "closed");
        }
    }
}
