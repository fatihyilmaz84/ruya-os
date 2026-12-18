//! The helper's steps for one accepted connection, over an injected [`Connection`] and
//! [`Fetch`], so every step is tested on any host; `main.rs` has the Linux socket and the HTTPS
//! client.
//!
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
//! The journal gets one line ([`describe`]): the request's verb, system and the outcome, never
//! a title.

use std::io;
use std::time::{Duration, Instant};

use ruya_romfetch_wire::reply::{chunks, encode_header, Header, Refusal, MAX_WEBP};
use ruya_romfetch_wire::request::{Request, MAX_REQUEST};
use ruya_romfetch_wire::table;
use ruya_systems::Systems;

use crate::dat::{self, MAX_DAT_BYTES};
use crate::fetch::{Fetch, FetchError};
use crate::url::{sibling_url, symlink_name, url_of};

/// One request as the socket gave it.
#[derive(Debug, Default)]
pub struct Received {
    pub data: Vec<u8>,
    /// How many descriptors came with it (a request has none; they are closed).
    pub fds: usize,
    /// The kernel cut the data or the descriptors short (`MSG_TRUNC`, `MSG_CTRUNC`).
    pub truncated: bool,
}

/// The accepted connection (the socket unit's `StandardInput=socket`).
pub trait Connection {
    /// The peer's uid (`SO_PEERCRED`), `None` when it cannot be read.
    fn peer_uid(&self) -> Option<u32>;
    /// One message of at most `max` bytes (one more is seen as `truncated`).
    fn receive(&mut self, max: usize) -> io::Result<Received>;
    fn send(&mut self, message: &[u8]) -> io::Result<()>;
}

/// What one connection got.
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
        FetchError::Redirect(_)
        | FetchError::Status(_)
        | FetchError::ContentEncoding
        | FetchError::TooLarge
        | FetchError::Short
        | FetchError::Malformed => Refusal::BadAnswer,
    }
}

/// One connection, all steps. `peer` is the uid of `PEER_USER` (`None` when there is no such
/// user: then every peer is refused); `systems` is systems.toml (`None` when it could not be
/// read: every request then fails).
pub fn serve<C: Connection>(
    conn: &mut C,
    peer: Option<u32>,
    systems: Option<&Systems>,
    fetch: &impl Fetch,
) -> io::Result<Served> {
    let uid = conn.peer_uid();
    if uid.is_none() || uid != peer {
        return refuse(conn, None, Refusal::NotThePeer, None);
    }
    let received = conn.receive(MAX_REQUEST)?;
    if received.truncated || received.fds != 0 {
        return refuse(
            conn,
            None,
            Refusal::Request(ruya_romfetch_wire::request::RequestError::BadRequest),
            None,
        );
    }
    let Some(systems) = systems else {
        return refuse(
            conn,
            None,
            Refusal::Failed,
            Some("systems.toml is unreadable".into()),
        );
    };
    let request = match Request::parse(&received.data, systems) {
        Ok(r) => r,
        Err(e) => return refuse(conn, None, Refusal::Request(e), None),
    };
    let what = what(&request);
    let cap = match request {
        Request::Dat { .. } => MAX_DAT_BYTES,
        Request::Art { .. } => ruya_play_art::THUMBNAIL_MAX_BYTES as usize,
    };
    let url = url_of(&request);
    let deadline = Deadline::new(fetch.budget());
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
                reply(conn, Header::Table(bytes.len()), &bytes)?;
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
        Request::Art { .. } => match ruya_play_art::vet_thumbnail(&body) {
            Ok(webp) if webp.len() <= MAX_WEBP => {
                reply(conn, Header::Webp(webp.len()), &webp)?;
                Ok(Served::Webp {
                    what,
                    bytes: webp.len(),
                })
            }
            Ok(webp) => refuse(
                conn,
                Some(what),
                Refusal::BadImage,
                Some(format!("its WebP is {} bytes, over {MAX_WEBP}", webp.len())),
            ),
            Err(r) => refuse(conn, Some(what), Refusal::BadImage, Some(r.code.into())),
        },
    }
}

/// A thumbnail's body that is a git symlink to a file of the same folder (`crate::url::symlink_name`)
/// is replaced by that file, fetched once with the same cap, the same client (host list, https,
/// timeouts) and no further hop: a second link is handed on as it is and the vetting refuses it.
/// The two GETs share the request's one [`Deadline`]: the second gets what is left, and none is
/// made (a `timeout`) once it is spent. Any other body is returned untouched.
fn follow_symlink(
    fetch: &impl Fetch,
    deadline: &Deadline,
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
struct Deadline {
    started: Instant,
    budget: Duration,
}

impl Deadline {
    fn new(budget: Duration) -> Deadline {
        Deadline {
            started: Instant::now(),
            budget,
        }
    }

    /// The budget less the time since the request began (zero once it is spent).
    fn left(&self) -> Duration {
        self.budget.saturating_sub(self.started.elapsed())
    }
}

/// The header, then the body in chunks.
fn reply<C: Connection>(conn: &mut C, header: Header, body: &[u8]) -> io::Result<()> {
    conn.send(&encode_header(header))?;
    for chunk in chunks(body) {
        conn.send(chunk)?;
    }
    Ok(())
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
        Served::Webp { what, bytes } => format!("{what}: webp of {bytes} bytes"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_romfetch_wire::reply::{decode_header, Body, CHUNK};
    use ruya_romfetch_wire::request::RequestError;
    use std::cell::{Cell, RefCell};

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

    struct Fake {
        uid: Option<u32>,
        request: Received,
        received: Cell<bool>,
        sent: Vec<Vec<u8>>,
    }

    impl Fake {
        fn new(uid: Option<u32>, data: &[u8]) -> Fake {
            Fake {
                uid,
                request: Received {
                    data: data.to_vec(),
                    ..Received::default()
                },
                received: Cell::new(false),
                sent: Vec::new(),
            }
        }

        /// The reply as the client reads it: the header and the reassembled body.
        fn reply(&self) -> (Header, Option<Vec<u8>>) {
            let header = decode_header(&self.sent[0]).expect("a header");
            let body = Body::of(header).map(|mut b| {
                for m in &self.sent[1..] {
                    assert!(m.len() <= CHUNK);
                    b.push(m).expect("a chunk");
                }
                b.finish().expect("the whole body")
            });
            if body.is_none() {
                assert_eq!(self.sent.len(), 1, "nothing after a refusal");
            }
            (header, body)
        }
    }

    impl Connection for Fake {
        fn peer_uid(&self) -> Option<u32> {
            self.uid
        }
        fn receive(&mut self, max: usize) -> io::Result<Received> {
            assert_eq!(max, MAX_REQUEST);
            self.received.set(true);
            Ok(std::mem::take(&mut self.request))
        }
        fn send(&mut self, m: &[u8]) -> io::Result<()> {
            self.sent.push(m.to_vec());
            Ok(())
        }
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
            let served = serve(&mut c, Some(PEER), Some(&systems()), &fetch).unwrap();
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
            assert!(!c.received.get(), "the request is not even received");
            assert!(fetch.asked.borrow().is_empty(), "nothing is fetched");
            assert_eq!(c.reply(), (Header::Refused(Refusal::NotThePeer), None));
        }
        // No such user: nobody is the peer.
        let mut c = Fake::new(Some(PEER), b"dat nes\n");
        let served = serve(&mut c, None, Some(&systems()), &Canned::new(Ok(dat(1)))).unwrap();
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
            c.request.fds = fds;
            c.request.truncated = truncated;
            let fetch = Canned::new(Ok(dat(1)));
            serve(&mut c, Some(PEER), Some(&systems()), &fetch).unwrap();
            assert_eq!(c.reply(), (Header::Refused(Refusal::Request(want)), None));
            assert!(fetch.asked.borrow().is_empty());
        }
        // systems.toml unreadable: every request fails, nothing is fetched.
        let mut c = Fake::new(Some(PEER), b"dat nes\n");
        let fetch = Canned::new(Ok(dat(1)));
        let served = serve(&mut c, Some(PEER), None, &fetch).unwrap();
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
        let served = serve(&mut c, Some(PEER), Some(&systems()), &fetch).unwrap();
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
        let served = serve(&mut c, Some(PEER), Some(&systems()), &fetch).unwrap();
        let (url, cap) = fetch.asked.borrow()[0].clone();
        assert!(
            url.ends_with("/Named_Boxarts/Some%20Game%20%28USA%29.png"),
            "{url}"
        );
        assert_eq!(cap, ruya_play_art::THUMBNAIL_MAX_BYTES as usize);
        let (header, body) = c.reply();
        let body = body.unwrap();
        assert_eq!(header, Header::Webp(body.len()));
        assert!(ruya_romfetch_wire::reply::webp_header_ok(&body));
        // The journal has the verb, the system and the kind, never the title.
        let line = describe(&served);
        assert!(line.starts_with("art nes boxart: webp of "), "{line}");
        assert!(!line.contains("Some Game"));
    }

    #[test]
    fn a_bad_dat_or_image_is_refused_and_nothing_else_is_sent() {
        let mut c = Fake::new(Some(PEER), b"dat nes\n");
        serve(
            &mut c,
            Some(PEER),
            Some(&systems()),
            &Canned::new(Ok(b"game (".to_vec())),
        )
        .unwrap();
        assert_eq!(c.reply(), (Header::Refused(Refusal::BadDat), None));
        // A JPEG behind a .png URL, and bytes that are no image at all.
        for bytes in [b"\xff\xd8\xff\xe0 not really".to_vec(), b"<html>".to_vec()] {
            let mut c = Fake::new(Some(PEER), b"art nes snap T\n");
            let served = serve(
                &mut c,
                Some(PEER),
                Some(&systems()),
                &Canned::new(Ok(bytes)),
            )
            .unwrap();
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
    }

    impl Fetch for Routes {
        fn budget(&self) -> Duration {
            self.budget
        }
        fn get(&self, url: &str, cap: usize, within: Duration) -> Result<Vec<u8>, FetchError> {
            self.asked.borrow_mut().push((url.to_owned(), cap));
            self.within.borrow_mut().push(within);
            std::thread::sleep(self.delay);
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
        }
    }

    fn serve_psx_disc_1(fetch: &Routes) -> (Fake, Served) {
        let systems = Systems::parse(
            "[[system]]\nid = \"psx\"\nname = \"PlayStation\"\nlibretro = \"Sony - PlayStation\"\ndat = \"redump\"\n",
        )
        .unwrap();
        let mut c = Fake::new(
            Some(PEER),
            b"art psx boxart Final Fantasy VII (USA) (Disc 1)\n",
        );
        let served = serve(&mut c, Some(PEER), Some(&systems), fetch).unwrap();
        (c, served)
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
        assert!(ruya_romfetch_wire::reply::webp_header_ok(&body));
        assert_eq!(
            describe(&served),
            format!("art psx boxart: webp of {} bytes", body.len())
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
        fetch.delay = Duration::from_millis(50);
        let (c, _) = serve_psx_disc_1(&fetch);
        assert!(matches!(c.reply().0, Header::Webp(_)));
        let within = fetch.within.borrow();
        assert_eq!(within.len(), 2);
        assert!(within[0] <= Duration::from_secs(60), "{within:?}");
        // The first GET took the delay: the second has at most the budget less that.
        assert!(
            within[1] <= within[0] - fetch.delay && !within[1].is_zero(),
            "{within:?}"
        );
    }

    #[test]
    fn a_spent_budget_is_a_timeout_without_the_second_get() {
        let mut fetch = psx_routes(&[
            (DISC_1, b"Final Fantasy VII (USA).png".to_vec()),
            (SET, png()),
        ]);
        fetch.budget = Duration::from_millis(30);
        fetch.delay = Duration::from_millis(60);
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
            (FetchError::Status(500), Refusal::BadAnswer),
            (FetchError::ContentEncoding, Refusal::BadAnswer),
            (FetchError::TooLarge, Refusal::BadAnswer),
            (FetchError::Short, Refusal::BadAnswer),
            (FetchError::Malformed, Refusal::BadAnswer),
        ] {
            let mut c = Fake::new(Some(PEER), b"art nes title T\n");
            let served = serve(
                &mut c,
                Some(PEER),
                Some(&systems()),
                &Canned::new(Err(e.clone())),
            )
            .unwrap();
            assert_eq!(c.reply(), (Header::Refused(want), None), "{e:?}");
            assert_eq!(
                describe(&served),
                format!("art nes title: refused: {want} ({e})")
            );
        }
    }
}
