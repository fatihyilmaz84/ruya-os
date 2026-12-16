//! The client of the ROM fetch helper `ruya-romfetch` (ADR-048 A14, RUY-1418): one system's
//! identification table ([`fetch_dat`]) or one identified entry's box art ([`fetch_art`],
//! RUY-1797), each fetched on a new connection to its socket (`ruya-romfetch.socket`,
//! `SOCK_SEQPACKET`, one request per connection). The request and the reply are the wire crate's
//! (`ruya_romfetch_wire`: `Request::line`, `decode_header`, `Body`, `webp_header_ok`); this module
//! only exchanges them (one body loop, [`ask`]), so the service links no HTTP or TLS code and
//! parses nothing from the network but that reply. A table is handed back as bytes: the caller
//! (`ident.rs`) decodes them with `table::decode`, which checks every rule again, before it keeps
//! or stores anything. A cover is handed back only when it passed the wire's `MAX_WEBP` cap (in
//! the header) and its one header and size check, `webp_header_ok`; nothing decodes it here.
//!
//! The exchange runs over an injected [`Exchange`] (`helper.rs`), so the reading of the reply is
//! tested on any host; [`Helper`] is the Linux connection (`ruya_seqpacket::connect`), where each
//! send and each receive gives up after [`WAIT`]. Whether a fetch may happen at all is the
//! caller's rule (artwork on, a dat set, no failure this run: `ident.rs`; an identified entry
//! without art or a remembered miss: `covers.rs`): a [`DatSource`] or an [`ArtSource`] fetches
//! when asked.

use std::fmt;
use std::io;
use std::path::PathBuf;
use std::time::Duration;

use ruya_romfetch_wire::reply::{decode_header, webp_header_ok, Body, Header, Refusal, MAX_HEADER};
use ruya_romfetch_wire::request::{ArtKind, Request};
use ruya_seqpacket::WireError;
use ruya_systems::System;

pub use crate::helper::Exchange;

/// How long one send or one receive on the helper's connection may take: longer than the
/// helper's own overall timeout for a fetch (`ruya-romfetch`'s `fetch::GLOBAL_TIMEOUT`, 120 s), so
/// the helper's `error timeout` arrives before this side gives up.
pub const WAIT: Duration = Duration::from_secs(150);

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
    /// The connection: no socket, a refused connect, a send or a receive that failed or timed out.
    Io(io::Error),
}

impl fmt::Display for FetchError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            FetchError::NoDat => f.write_str("the system has no dat set"),
            FetchError::Refused(r) => write!(f, "the helper refused: {r}"),
            FetchError::Wire(e) => write!(f, "the reply broke the wire: {e}"),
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

/// Where a system's identification table comes from: the helper ([`HelperDat`]) or a fake in
/// tests.
pub trait DatSource {
    /// The encoded table of `system`'s dat (`ruya_romfetch_wire::table::encode`'s bytes, not
    /// decoded here).
    fn dat(&self, system: &System) -> Result<Vec<u8>, FetchError>;
}

/// Where an identified entry's box art comes from (RUY-1797): the helper ([`Helper`],
/// [`fetch_art`]) or a fake in tests. Whether a cover may be fetched at all is `covers.rs`'s rule.
pub trait ArtSource {
    /// The box art of `title`, a matched row's raw dat title, in `system`: a WebP that passed the
    /// wire's `MAX_WEBP` and `webp_header_ok`.
    fn boxart(&self, system: &System, title: &str) -> Result<Vec<u8>, FetchError>;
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

/// The box art of `title` (a matched row's raw dat title, `covers.rs`) over `conn`: the request
/// `art <system> boxart <title>`, the WebP in its chunks ([`ask`]: the wire's `MAX_WEBP` is the
/// header's cap), then the wire's one header and size check, `webp_header_ok`. A refusal, a
/// table, a broken body or bytes that are not a WebP are the error; nothing is decoded here.
pub fn fetch_art(
    conn: &mut impl Exchange,
    system: &System,
    title: &str,
) -> Result<Vec<u8>, FetchError> {
    let request = Request::Art {
        system: system.clone(),
        kind: ArtKind::Boxart,
        title: title.to_owned(),
    };
    let bytes = ask(conn, &request, Kind::Webp)?;
    if !webp_header_ok(&bytes) {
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
    conn.send(request.line().as_bytes())?;
    let header = decode_header(&conn.receive(MAX_HEADER)?)?;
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
    let mut body = Body::of(header).expect("an ok header has a body");
    while !body.is_complete() {
        let message = conn.receive(body.next_len())?;
        body.push(&message)?;
    }
    Ok(body.finish()?)
}

/// The helper's socket (Linux; off Linux every fetch is an `Io` error: there is no helper): one
/// new connection per request, a table's ([`DatSource`]) or a cover's ([`ArtSource`]).
#[derive(Debug, Clone)]
pub struct Helper {
    socket: PathBuf,
}

impl Helper {
    pub fn new(socket: impl Into<PathBuf>) -> Helper {
        Helper {
            socket: socket.into(),
        }
    }

    /// A new connection to the socket, each send and receive bounded by [`WAIT`].
    #[cfg(target_os = "linux")]
    fn connect(&self) -> Result<crate::helper::Connection, FetchError> {
        let socket = ruya_seqpacket::connect(&self.socket, WAIT)?;
        Ok(crate::helper::Connection(socket))
    }

    #[cfg(not(target_os = "linux"))]
    fn connect(&self) -> Result<NoConnection, FetchError> {
        Err(FetchError::Io(io::Error::new(
            io::ErrorKind::Unsupported,
            format!("no ROM fetch helper off Linux ({})", self.socket.display()),
        )))
    }
}

/// Off Linux there is no connection: [`Helper::connect`] always fails, so none is ever made.
#[cfg(not(target_os = "linux"))]
pub enum NoConnection {}

#[cfg(not(target_os = "linux"))]
impl Exchange for NoConnection {
    fn send(&mut self, _message: &[u8]) -> io::Result<()> {
        match *self {}
    }
    fn receive(&mut self, _max: usize) -> io::Result<Vec<u8>> {
        match *self {}
    }
}

impl Default for Helper {
    /// `ruya_romfetch_wire::SOCKET`.
    fn default() -> Helper {
        Helper::new(ruya_romfetch_wire::SOCKET)
    }
}

impl DatSource for Helper {
    fn dat(&self, system: &System) -> Result<Vec<u8>, FetchError> {
        fetch_dat(&mut self.connect()?, system)
    }
}

impl ArtSource for Helper {
    fn boxart(&self, system: &System, title: &str) -> Result<Vec<u8>, FetchError> {
        fetch_art(&mut self.connect()?, system, title)
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use ruya_romfetch_wire::reply::{chunks, encode_header, CHUNK, MAX_WEBP};
    use ruya_romfetch_wire::request::RequestError;
    use ruya_romfetch_wire::table::{self, Row, Table};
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
            Vec::new(),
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

    /// RUY-1797: a cover is asked by the row's title as one `art <system> boxart <title>` line and
    /// arrives whole over several chunks.
    #[test]
    fn a_cover_arrives_whole_and_is_asked_by_its_title() {
        let bytes = webp(2 * CHUNK + 5);
        let mut f = reply(Header::Webp(bytes.len()), &bytes);
        let got = fetch_art(&mut f, &system(true), "Super Game (USA) (Rev 1)").unwrap();
        assert_eq!(got, bytes);
        assert_eq!(
            f.sent,
            [b"art nes boxart Super Game (USA) (Rev 1)\n".to_vec()]
        );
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
                    fetch_art(&mut f, &system(true), "T"),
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
            fetch_art(&mut f, &system(true), "T"),
            Err(FetchError::Wire(WireError(w))) if w.contains("over its cap")
        ));
        assert_eq!(f.replies.len(), 1, "no body read");
        let t = table_bytes(1);
        let mut f = reply(Header::Table(t.len()), &t);
        assert!(matches!(
            fetch_art(&mut f, &system(true), "T"),
            Err(FetchError::Wire(_))
        ));
        let mut f = reply(Header::Refused(Refusal::NotFound), &[]);
        assert!(matches!(
            fetch_art(&mut f, &system(true), "T"),
            Err(FetchError::Refused(Refusal::NotFound))
        ));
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
