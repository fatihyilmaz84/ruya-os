//! The client of the ROM fetch helper `ruya-romfetch` (ADR-048 A14, RUY-1418): one system's
//! identification table ([`fetch_dat`]), on a connection of its own to its socket
//! (`ruya-romfetch.socket`, `SOCK_SEQPACKET`), or identified entries' pictures ([`fetch_art`],
//! RUY-1797), many on one connection, one after the other ([`Pictures`], ADR-048 A35 points 1 to 3,
//! RUY-1442). The request and the reply are the wire crate's
//! (`ruya_romfetch_wire`: `Request::line`, `decode_header`) and `ruya_seqpacket::body`'s; this module
//! only exchanges them (one body loop, [`ask`]), so the service links no HTTP or TLS code and
//! parses nothing from the network but that reply. A table is handed back as bytes: the caller
//! (`ident.rs`) decodes them with `table::decode`, which checks every rule again, before it keeps
//! or stores anything. A picture is handed back only when it passed the wire's `MAX_WEBP` cap (in
//! the header) and its one header and size check, `webp_header_ok`; nothing decodes it here.
//!
//! The exchange runs over an injected [`Exchange`] (`ruya_seqpacket::client`), so the reading of the reply is
//! tested on any host; [`Helper`] is the Linux connection (`ruya_seqpacket::connect`), where each
//! send and each receive gives up after [`WAIT`]. Whether a fetch may happen at all is the
//! caller's rule (artwork on, a dat set, no failure this run: `ident.rs`; an identified entry
//! without the picture or a remembered miss: `covers.rs`): a [`DatSource`] or an [`ArtSource`] fetches
//! when asked.

use std::fmt;
use std::io;
use std::path::{Path, PathBuf};
use std::time::Duration;

use ruya_romfetch_wire::reply::{decode_header, Header, Refusal, MAX_WEBP};
use ruya_romfetch_wire::request::{ArtKind, Request};
use ruya_romfetch_wire::SESSION_REQUESTS;
use ruya_seqpacket::body::{webp_header_ok, MAX_HEADER};
use ruya_seqpacket::client::{Client, Exchange};
use ruya_seqpacket::WireError;
use ruya_systems::System;

/// How long one send or one receive on the helper's connection may take: longer than the
/// helper's own overall timeout for a fetch (`ruya-romfetch`'s `fetch::GLOBAL_TIMEOUT`, 120 s), so
/// the helper's `error timeout` arrives before this side gives up.
pub const WAIT: Duration = Duration::from_secs(150);

/// Who could not answer a request that may be answered later ([`FetchError::later`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Later {
    /// The server: it could not be reached or wants no more requests now, for this one at least.
    Server,
    /// The helper: its socket failed, so no other request would get further.
    Helper,
}

/// Why no table arrived.
#[derive(Debug)]
pub enum FetchError {
    /// The system names no dat set in systems.toml: there is nothing to ask for.
    NoDat,
    /// The helper refused: its word (`not-found`, `unreachable`, `timeout`, `bad-dat`, ...).
    Refused(Refusal),
    /// The reply broke the wire: a header off its grammar or over its cap, a WebP where a table
    /// was asked, a body that ended short or ran past its length, a message with a descriptor.
    Wire(WireError),
    /// The connection ended before an answer began (`Pictures` asks a reused one's request again).
    Ended,
    /// The connection: no socket, a refused connect, a send or a receive that failed or timed out.
    Io(io::Error),
}

impl fmt::Display for FetchError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            FetchError::NoDat => f.write_str("the system has no dat set"),
            FetchError::Refused(r) => write!(f, "the helper refused: {r}"),
            FetchError::Wire(e) => write!(f, "the reply broke the wire: {e}"),
            FetchError::Ended => f.write_str("the helper closed the connection without an answer"),
            FetchError::Io(e) => write!(f, "the helper's socket: {e}"),
        }
    }
}

impl From<WireError> for FetchError {
    fn from(e: WireError) -> FetchError {
        FetchError::Wire(e)
    }
}

impl From<io::Error> for FetchError {
    fn from(e: io::Error) -> FetchError {
        FetchError::Io(e)
    }
}

impl FetchError {
    /// Whether the same request may be answered later (ADR-048 A35 point 6, A38 points 1 and 2),
    /// and who failed: `None` when the failure is the request's own.
    pub fn later(&self) -> Option<Later> {
        match self {
            FetchError::Refused(Refusal::Unreachable | Refusal::Timeout | Refusal::TryLater) => {
                Some(Later::Server)
            }
            FetchError::Io(_) => Some(Later::Helper),
            _ => None,
        }
    }
}

/// Where a system's identification table comes from: the helper ([`Helper`]) or a fake in tests.
pub trait DatSource {
    /// The encoded table of `system`'s dat (`ruya_romfetch_wire::table::encode`'s bytes, not
    /// decoded here).
    fn dat(&mut self, system: &System) -> Result<Vec<u8>, FetchError>;
}

/// Where an identified entry's pictures come from (RUY-1797): the helper ([`Helper`],
/// [`fetch_art`]) or a fake in tests. Whether one may be fetched at all is `covers.rs`'s rule.
pub trait ArtSource {
    /// The `kind` picture of `title`, a matched row's raw dat title, in `system`: a WebP that passed
    /// the wire's `MAX_WEBP` and `webp_header_ok`.
    fn picture(
        &mut self,
        system: &System,
        kind: ArtKind,
        title: &str,
    ) -> Result<Vec<u8>, FetchError>;
    /// No picture is wanted now: what was kept open for the next one is closed.
    fn close(&mut self);
}

/// The table of `system` over `conn`: the `dat` request, then the header and the body in its
/// chunks, each checked by the wire crate ([`ask`]). A refusal, another kind of body or a broken
/// body is the error.
pub fn fetch_dat(conn: &mut impl Exchange, system: &System) -> Result<Vec<u8>, FetchError> {
    let set = system.dat.ok_or(FetchError::NoDat)?;
    let request = Request::Dat {
        system: system.clone(),
        set,
    };
    ask(conn, &request, Kind::Table)
}

/// The `kind` picture of `title` (a matched row's raw dat title, `covers.rs`) over `conn`: the request
/// `art <system> <kind> <title>`, the WebP in its chunks ([`ask`]: the wire's `MAX_WEBP` is the
/// header's cap), then the wire's one header and size check, `webp_header_ok`. A refusal, a
/// table, a broken body or bytes that are not a WebP are the error; nothing is decoded here.
pub fn fetch_art(
    conn: &mut impl Exchange,
    system: &System,
    kind: ArtKind,
    title: &str,
) -> Result<Vec<u8>, FetchError> {
    let request = Request::Art {
        system: system.clone(),
        kind,
        title: title.to_owned(),
    };
    let bytes = ask(conn, &request, Kind::Webp)?;
    if !webp_header_ok(&bytes, MAX_WEBP) {
        return Err(WireError("the body is not a WebP").into());
    }
    Ok(bytes)
}

/// The kind of body a request asks for.
#[derive(Debug, Clone, Copy)]
enum Kind {
    Table,
    Webp,
}

/// One exchange: `request`'s line, then the header (`decode_header`, which holds its kind's cap)
/// and the body of the kind asked for in its chunks (`Body`: the header's length is the cap and
/// the promise). A refusal and the other kind of body are the error.
fn ask(conn: &mut impl Exchange, request: &Request, kind: Kind) -> Result<Vec<u8>, FetchError> {
    conn.send(request.line().as_bytes()).map_err(unanswered)?;
    let first = conn.receive(MAX_HEADER).map_err(unanswered)?;
    if first.is_empty() {
        return Err(FetchError::Ended);
    }
    let header = decode_header(&first)?;
    match (header, kind) {
        (Header::Refused(r), _) => return Err(FetchError::Refused(r)),
        (Header::Table(_), Kind::Table) | (Header::Webp(_), Kind::Webp) => {}
        (Header::Webp(_), Kind::Table) => {
            return Err(WireError("a WebP where a table was asked").into())
        }
        (Header::Table(_), Kind::Webp) => {
            return Err(WireError("a table where a WebP was asked").into())
        }
    }
    // An `ok` header always announces a body.
    let mut body = header.body().expect("an ok header has a body");
    while !body.is_complete() {
        let message = conn.receive(body.next_len())?;
        body.push(&message)?;
    }
    Ok(body.finish()?)
}

/// An error before the answer's first message: the peer closed the connection (its unread request
/// makes that a reset), or the socket failed.
fn unanswered(e: io::Error) -> FetchError {
    match e.kind() {
        io::ErrorKind::BrokenPipe
        | io::ErrorKind::ConnectionReset
        | io::ErrorKind::ConnectionAborted
        | io::ErrorKind::NotConnected => FetchError::Ended,
        _ => FetchError::Io(e),
    }
}

/// The pictures' one connection (ADR-048 A35 points 1 to 3), kept open between requests: at most
/// `SESSION_REQUESTS` on it, one after the other. The helper ends it by its own limits
/// (`ruya_romfetch_wire`'s docs) at any time between two answers.
pub struct Pictures<C> {
    /// The connection and the requests it carried.
    open: Option<(C, usize)>,
}

impl<C> Default for Pictures<C> {
    fn default() -> Pictures<C> {
        Pictures { open: None }
    }
}

impl<C: Exchange> Pictures<C> {
    /// [`fetch_art`] over the open connection, or a new one of `connect`. A reused connection that
    /// ended before an answer began is replaced once and the same request asked again; a new one
    /// that does is [`FetchError::Ended`]. A connection is kept only after an answer that leaves
    /// it in step: a whole picture, or a refusal that is not of the request itself.
    pub fn fetch(
        &mut self,
        connect: impl Fn() -> Result<C, FetchError>,
        system: &System,
        kind: ArtKind,
        title: &str,
    ) -> Result<Vec<u8>, FetchError> {
        if let Some((mut conn, asked)) = self.open.take().filter(|(_, n)| *n < SESSION_REQUESTS) {
            match fetch_art(&mut conn, system, kind, title) {
                Err(FetchError::Ended) => {}
                got => return self.keep(conn, asked + 1, got),
            }
        }
        let mut conn = connect()?;
        let got = fetch_art(&mut conn, system, kind, title);
        self.keep(conn, 1, got)
    }

    fn keep(
        &mut self,
        conn: C,
        asked: usize,
        got: Result<Vec<u8>, FetchError>,
    ) -> Result<Vec<u8>, FetchError> {
        let in_step = match &got {
            Ok(_) => true,
            Err(FetchError::Refused(r)) => !matches!(r, Refusal::NotThePeer | Refusal::Request(_)),
            Err(_) => false,
        };
        if in_step {
            self.open = Some((conn, asked));
        }
        got
    }

    pub fn close(&mut self) {
        self.open = None;
    }
}

/// The helper's socket (Linux; off Linux every fetch is an `Io` error: there is no helper): a new
/// connection per table ([`DatSource`]), one kept for the pictures ([`ArtSource`], [`Pictures`]).
/// The two are never open together.
pub struct Helper {
    socket: PathBuf,
    pictures: Pictures<Client>,
}

impl Helper {
    pub fn new(socket: impl Into<PathBuf>) -> Helper {
        Helper {
            socket: socket.into(),
            pictures: Pictures::default(),
        }
    }

    /// A new connection to the socket, each send and receive bounded by [`WAIT`].
    #[cfg(target_os = "linux")]
    fn connect(socket: &Path) -> Result<Client, FetchError> {
        let socket = ruya_seqpacket::connect(socket, WAIT)?;
        Ok(Client(socket))
    }

    #[cfg(not(target_os = "linux"))]
    fn connect(socket: &Path) -> Result<Client, FetchError> {
        Err(FetchError::Io(io::Error::new(
            io::ErrorKind::Unsupported,
            format!("no ROM fetch helper off Linux ({})", socket.display()),
        )))
    }
}

impl Default for Helper {
    /// `ruya_romfetch_wire::SOCKET`.
    fn default() -> Helper {
        Helper::new(ruya_romfetch_wire::SOCKET)
    }
}

impl DatSource for Helper {
    fn dat(&mut self, system: &System) -> Result<Vec<u8>, FetchError> {
        self.pictures.close();
        fetch_dat(&mut Helper::connect(&self.socket)?, system)
    }
}

impl ArtSource for Helper {
    fn picture(
        &mut self,
        system: &System,
        kind: ArtKind,
        title: &str,
    ) -> Result<Vec<u8>, FetchError> {
        let connect = || Helper::connect(&self.socket);
        self.pictures.fetch(connect, system, kind, title)
    }

    fn close(&mut self) {
        self.pictures.close();
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use ruya_romfetch_wire::reply::encode_header;
    use ruya_romfetch_wire::request::RequestError;
    use ruya_romfetch_wire::table::{self, Row, Table};
    use ruya_seqpacket::body::{chunks, CHUNK};
    use ruya_systems::Systems;
    use std::collections::VecDeque;

    /// The helper's side of one connection, as messages: what it will send, what it was sent.
    #[derive(Default)]
    pub(crate) struct Fake {
        pub(crate) replies: VecDeque<Vec<u8>>,
        pub(crate) sent: Vec<Vec<u8>>,
    }

    impl Exchange for Fake {
        fn send(&mut self, message: &[u8]) -> io::Result<()> {
            self.sent.push(message.to_vec());
            Ok(())
        }
        fn receive(&mut self, max: usize) -> io::Result<Vec<u8>> {
            // As recvmsg with a buffer of max + 1 bytes: a longer message is cut there.
            let mut m = self.replies.pop_front().unwrap_or_default();
            m.truncate(max + 1);
            Ok(m)
        }
    }

    fn system(dat: bool) -> System {
        let text = format!(
            "[[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"Nintendo - Nintendo Entertainment System\"\n{}",
            if dat { "dat = \"no-intro\"\n" } else { "" }
        );
        Systems::parse(&text).unwrap().list()[0].clone()
    }

    fn table_bytes(rows: u32) -> Vec<u8> {
        let mut t = Table::new();
        for n in 0..rows {
            t.insert(Row {
                sha1: format!("{n:040x}"),
                crc32: None,
                title: format!("Game {n} (USA) with a title long enough to fill a chunk or two"),
                region: "USA".into(),
                serial: String::new(),
            })
            .unwrap();
        }
        table::encode(&t)
    }

    /// The helper's reply: a header, then the body in its chunks.
    pub(crate) fn reply(header: Header, body: &[u8]) -> Fake {
        let mut f = Fake::default();
        f.replies.push_back(encode_header(header));
        f.replies.extend(chunks(body).map(<[u8]>::to_vec));
        f
    }

    #[test]
    fn a_table_arrives_whole_over_several_chunks() {
        let bytes = table_bytes(3000);
        assert!(bytes.len() > 2 * CHUNK, "the test needs three chunks");
        let mut f = reply(Header::Table(bytes.len()), &bytes);
        assert_eq!(fetch_dat(&mut f, &system(true)).unwrap(), bytes);
        assert_eq!(
            f.sent,
            [b"dat nes\n".to_vec()],
            "one request, the wire's line"
        );
        assert!(f.replies.is_empty());
    }

    #[test]
    fn a_refusal_and_another_body_are_errors() {
        let mut f = reply(Header::Refused(Refusal::Unreachable), &[]);
        assert!(matches!(
            fetch_dat(&mut f, &system(true)),
            Err(FetchError::Refused(Refusal::Unreachable))
        ));
        let mut f = reply(
            Header::Refused(Refusal::Request(RequestError::UnknownSystem)),
            &[],
        );
        assert!(matches!(
            fetch_dat(&mut f, &system(true)),
            Err(FetchError::Refused(Refusal::Request(
                RequestError::UnknownSystem
            )))
        ));
        let mut f = reply(Header::Webp(12), b"RIFF\x04\x00\x00\x00WEBP");
        assert!(matches!(
            fetch_dat(&mut f, &system(true)),
            Err(FetchError::Wire(_))
        ));
    }

    /// A hostile helper: a body that ends short (the connection closed), a chunk past the length,
    /// a header off its grammar or over its cap.
    #[test]
    fn a_broken_reply_is_refused() {
        let bytes = table_bytes(10);
        let mut short = reply(Header::Table(bytes.len() + 5), &bytes);
        assert!(matches!(
            fetch_dat(&mut short, &system(true)),
            Err(FetchError::Wire(WireError(w))) if w.contains("empty chunk")
        ));
        let mut long = Fake::default();
        long.replies.push_back(encode_header(Header::Table(4)));
        long.replies.push_back(vec![1; 9]);
        assert!(matches!(
            fetch_dat(&mut long, &system(true)),
            Err(FetchError::Wire(WireError(w))) if w.contains("past the announced length")
        ));
        for header in [
            b"ok table 99999999\n".to_vec(),
            b"ok table\n".to_vec(),
            format!("error {}\n", "x".repeat(MAX_HEADER)).into_bytes(),
        ] {
            let mut f = Fake::default();
            f.replies.push_back(header.clone());
            assert!(
                matches!(fetch_dat(&mut f, &system(true)), Err(FetchError::Wire(_))),
                "{:?}",
                String::from_utf8_lossy(&header)
            );
        }
    }

    /// A WebP of `n` bytes whose container header holds (`webp_header_ok`).
    pub(crate) fn webp(n: usize) -> Vec<u8> {
        let mut b = vec![0u8; n.max(12)];
        b[0..4].copy_from_slice(b"RIFF");
        let size = (b.len() - 8) as u32;
        b[4..8].copy_from_slice(&size.to_le_bytes());
        b[8..12].copy_from_slice(b"WEBP");
        b
    }

    const BOXART: ArtKind = ArtKind::Boxart;

    /// RUY-1797: a picture is asked by its kind and the row's title as one `art <system> <kind>
    /// <title>` line and arrives whole over several chunks.
    #[test]
    fn a_cover_arrives_whole_and_is_asked_by_its_title() {
        let bytes = webp(2 * CHUNK + 5);
        let mut f = reply(Header::Webp(bytes.len()), &bytes);
        let got = fetch_art(&mut f, &system(true), BOXART, "Super Game (USA) (Rev 1)").unwrap();
        assert_eq!(got, bytes);
        assert_eq!(
            f.sent,
            [b"art nes boxart Super Game (USA) (Rev 1)\n".to_vec()]
        );
        let mut f = reply(Header::Webp(bytes.len()), &bytes);
        fetch_art(&mut f, &system(true), ArtKind::Snap, "T").unwrap();
        assert_eq!(f.sent, [b"art nes snap T\n".to_vec()]);
    }

    /// Criterion: a body that is not a WebP (its header or its size field off) or that is over the
    /// wire's MAX_WEBP is the error, never bytes to store; a table or a refusal too.
    #[test]
    fn a_cover_that_is_not_a_webp_or_oversized_is_refused() {
        let mut bad_magic = webp(64);
        bad_magic[8..12].copy_from_slice(b"WEBX");
        let mut bad_size = webp(64);
        bad_size[4] ^= 1;
        let png = b"\x89PNG\r\n\x1a\n0000".to_vec();
        for (n, body) in [bad_magic, bad_size, png].into_iter().enumerate() {
            let mut f = reply(Header::Webp(body.len()), &body);
            assert!(
                matches!(
                    fetch_art(&mut f, &system(true), BOXART, "T"),
                    Err(FetchError::Wire(_))
                ),
                "case {n}"
            );
        }
        // Over the cap: the header is refused before a byte of the body is read.
        let mut f = Fake::default();
        f.replies
            .push_back(format!("ok webp {}\n", MAX_WEBP + 1).into_bytes());
        f.replies.push_back(vec![0; 16]);
        assert!(matches!(
            fetch_art(&mut f, &system(true), BOXART, "T"),
            Err(FetchError::Wire(WireError(w))) if w.contains("over its cap")
        ));
        assert_eq!(f.replies.len(), 1, "no body read");
        let t = table_bytes(1);
        let mut f = reply(Header::Table(t.len()), &t);
        assert!(matches!(
            fetch_art(&mut f, &system(true), BOXART, "T"),
            Err(FetchError::Wire(_))
        ));
        let mut f = reply(Header::Refused(Refusal::NotFound), &[]);
        assert!(matches!(
            fetch_art(&mut f, &system(true), BOXART, "T"),
            Err(FetchError::Refused(Refusal::NotFound))
        ));
    }

    /// The helper's sockets for [`Pictures`]: each new connection answers its count of requests,
    /// then ends as `ends` says.
    struct Sockets {
        answers: std::cell::RefCell<VecDeque<usize>>,
        ends: Option<io::ErrorKind>,
        /// The connection each request was sent on.
        sent: std::rc::Rc<std::cell::RefCell<Vec<usize>>>,
        made: std::cell::Cell<usize>,
    }

    struct Socket {
        n: usize,
        answers: usize,
        ends: Option<io::ErrorKind>,
        reply: Fake,
        sent: std::rc::Rc<std::cell::RefCell<Vec<usize>>>,
    }

    impl Sockets {
        fn new(answers: &[usize], ends: Option<io::ErrorKind>) -> Sockets {
            Sockets {
                answers: std::cell::RefCell::new(answers.iter().copied().collect()),
                ends,
                sent: std::rc::Rc::default(),
                made: std::cell::Cell::new(0),
            }
        }

        fn connect(&self) -> Result<Socket, FetchError> {
            let answers = self.answers.borrow_mut().pop_front();
            let answers = answers.ok_or_else(|| io::Error::other("refused"))?;
            self.made.set(self.made.get() + 1);
            Ok(Socket {
                n: self.made.get(),
                answers,
                ends: self.ends,
                reply: Fake::default(),
                sent: self.sent.clone(),
            })
        }
    }

    impl Exchange for Socket {
        fn send(&mut self, message: &[u8]) -> io::Result<()> {
            self.sent.borrow_mut().push(self.n);
            if self.answers > 0 {
                self.answers -= 1;
                self.reply = match message.ends_with(b"missing\n") {
                    true => reply(Header::Refused(Refusal::NotFound), &[]),
                    false => reply(Header::Webp(20), &webp(20)),
                };
            }
            Ok(())
        }
        fn receive(&mut self, max: usize) -> io::Result<Vec<u8>> {
            match (self.reply.replies.is_empty(), self.ends) {
                (true, Some(kind)) => Err(kind.into()),
                _ => self.reply.receive(max),
            }
        }
    }

    /// RUY-1442: the pictures share one connection, a refused one among them, up to the wire's 64
    /// requests; after `close` the next one makes a new connection.
    #[test]
    fn pictures_share_a_connection_up_to_its_limit() {
        let sockets = Sockets::new(&[1000, 1000, 1000], None);
        let mut pictures = Pictures::default();
        let mut ask =
            |title: &str| pictures.fetch(|| sockets.connect(), &system(true), BOXART, title);
        for n in 0..SESSION_REQUESTS {
            let got = ask(if n % 3 == 1 { "missing" } else { "T" });
            assert_eq!(got.is_err(), n % 3 == 1);
        }
        assert_eq!(sockets.made.get(), 1);
        ask("T").unwrap();
        assert_eq!(sockets.made.get(), 2, "the 65th has a new one");
        pictures.close();
        pictures
            .fetch(|| sockets.connect(), &system(true), BOXART, "T")
            .unwrap();
        assert_eq!(sockets.made.get(), 3);
    }

    /// RUY-1442 criterion: a reused connection that ends before an answer (closed, reset) is
    /// replaced once and the request asked again; a new one that ends is `Ended`, asked once; a
    /// connection that cannot be made is `Io`.
    #[test]
    fn a_reused_connection_that_ends_is_replaced_once() {
        for ends in [None, Some(io::ErrorKind::ConnectionReset)] {
            let sockets = Sockets::new(&[1, 1, 0, 0], ends);
            let mut pictures = Pictures::default();
            let mut ask = || pictures.fetch(|| sockets.connect(), &system(true), BOXART, "T");
            ask().unwrap();
            ask().unwrap();
            assert_eq!(
                *sockets.sent.borrow(),
                [1, 1, 2],
                "asked again on a new one"
            );
            assert!(matches!(ask(), Err(FetchError::Ended)));
            assert_eq!(*sockets.sent.borrow(), [1, 1, 2, 2, 3], "replaced once");
            assert!(matches!(ask(), Err(FetchError::Ended)));
            assert_eq!(
                *sockets.sent.borrow(),
                [1, 1, 2, 2, 3, 4],
                "a new one: once"
            );
            assert!(matches!(ask(), Err(FetchError::Io(_))));
        }
    }

    /// A connection whose answer broke the wire, or whose request was refused, is not used again.
    #[test]
    fn a_connection_out_of_step_is_dropped() {
        for broken in [
            reply(Header::Table(4), &[1; 4]),
            reply(
                Header::Refused(Refusal::Request(RequestError::BadTitle)),
                &[],
            ),
        ] {
            let mut pictures = Pictures::default();
            let first = std::cell::Cell::new(Some(broken));
            let connect = || {
                let good = || reply(Header::Webp(20), &webp(20));
                Ok(first.take().unwrap_or_else(good))
            };
            assert!(pictures.fetch(connect, &system(true), BOXART, "T").is_err());
            pictures.fetch(connect, &system(true), BOXART, "T").unwrap();
        }
    }

    #[test]
    fn a_system_without_a_dat_set_asks_nothing() {
        let mut f = Fake::default();
        assert!(matches!(
            fetch_dat(&mut f, &system(false)),
            Err(FetchError::NoDat)
        ));
        assert!(f.sent.is_empty());
    }
}
