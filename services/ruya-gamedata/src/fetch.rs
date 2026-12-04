//! The client of the ROM fetch helper `ruya-romfetch` (ADR-048 A14, RUY-1418): one system's
//! identification table, fetched on a new connection to its socket (`ruya-romfetch.socket`,
//! `SOCK_SEQPACKET`, one request per connection). The request and the reply are the wire crate's
//! (`ruya_romfetch_wire`: `Request::line`, `decode_header`, `Body`); this module only exchanges
//! them, so the service links no HTTP or TLS code and parses nothing from the network but that
//! reply. The body is handed back as bytes: the caller (`ident.rs`) decodes them with
//! `table::decode`, which checks every rule again, before it keeps or stores anything.
//!
//! The exchange runs over an injected [`Exchange`], so the reading of the reply is tested on any
//! host; [`HelperDat`] is the Linux connection (`ruya_seqpacket::connect`), where each send and
//! each receive gives up after [`WAIT`]. Whether a fetch may happen at all (artwork on, a dat set,
//! no failure this run) is `ident.rs`'s rule: a [`DatSource`] fetches when asked.

use std::fmt;
use std::io;
use std::path::PathBuf;
use std::time::Duration;

use ruya_romfetch_wire::reply::{decode_header, Body, Header, Refusal, MAX_HEADER};
use ruya_romfetch_wire::request::Request;
use ruya_seqpacket::WireError;
use ruya_systems::System;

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

/// One connection to the helper.
pub trait Exchange {
    /// Send one message whole.
    fn send(&mut self, message: &[u8]) -> io::Result<()>;
    /// One message of at most `max` bytes (one byte more when it was longer, so the wire refuses
    /// it); an empty one when the helper closed the connection. A message that came with a
    /// descriptor, or was cut by the kernel, is an error.
    fn receive(&mut self, max: usize) -> io::Result<Vec<u8>>;
}

/// The table of `system` over `conn`: the `dat` request, then the header and the body in its
/// chunks, each checked by the wire crate. A refusal, another kind of body or a broken body is
/// the error.
pub fn fetch_dat(conn: &mut impl Exchange, system: &System) -> Result<Vec<u8>, FetchError> {
    let set = system.dat.ok_or(FetchError::NoDat)?;
    let request = Request::Dat {
        system: system.clone(),
        set,
    };
    conn.send(request.line().as_bytes())?;
    let header = decode_header(&conn.receive(MAX_HEADER)?)?;
    let mut body = match header {
        Header::Refused(r) => return Err(FetchError::Refused(r)),
        Header::Webp(_) => return Err(WireError("a WebP where a table was asked").into()),
        // A table's header always announces a body.
        Header::Table(_) => Body::of(header).expect("a table header has a body"),
    };
    while !body.is_complete() {
        let message = conn.receive(body.next_len())?;
        body.push(&message)?;
    }
    Ok(body.finish()?)
}

/// The helper's socket (Linux; off Linux every fetch is an `Io` error: there is no helper).
#[derive(Debug, Clone)]
pub struct HelperDat {
    socket: PathBuf,
}

impl HelperDat {
    pub fn new(socket: impl Into<PathBuf>) -> HelperDat {
        HelperDat {
            socket: socket.into(),
        }
    }
}

impl Default for HelperDat {
    /// `ruya_romfetch_wire::SOCKET`.
    fn default() -> HelperDat {
        HelperDat::new(ruya_romfetch_wire::SOCKET)
    }
}

#[cfg(target_os = "linux")]
impl DatSource for HelperDat {
    fn dat(&self, system: &System) -> Result<Vec<u8>, FetchError> {
        use std::os::fd::{AsFd, OwnedFd};

        struct Connection(OwnedFd);

        impl Exchange for Connection {
            fn send(&mut self, message: &[u8]) -> io::Result<()> {
                ruya_seqpacket::send(self.0.as_fd(), message)
            }
            fn receive(&mut self, max: usize) -> io::Result<Vec<u8>> {
                let got = ruya_seqpacket::receive(self.0.as_fd(), max, 0)?;
                if got.truncated || !got.fds.is_empty() {
                    return Err(io::Error::other(
                        "a message was cut or came with a descriptor",
                    ));
                }
                Ok(got.data)
            }
        }

        let mut conn = Connection(ruya_seqpacket::connect(&self.socket, WAIT)?);
        fetch_dat(&mut conn, system)
    }
}

#[cfg(not(target_os = "linux"))]
impl DatSource for HelperDat {
    fn dat(&self, _system: &System) -> Result<Vec<u8>, FetchError> {
        Err(FetchError::Io(io::Error::new(
            io::ErrorKind::Unsupported,
            format!("no ROM fetch helper off Linux ({})", self.socket.display()),
        )))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_romfetch_wire::reply::{chunks, encode_header, CHUNK};
    use ruya_romfetch_wire::request::RequestError;
    use ruya_romfetch_wire::table::{self, Row, Table};
    use ruya_systems::Systems;
    use std::collections::VecDeque;

    /// The helper's side of one connection, as messages: what it will send, what it was sent.
    #[derive(Default)]
    struct Fake {
        replies: VecDeque<Vec<u8>>,
        sent: Vec<Vec<u8>>,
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
    fn reply(header: Header, body: &[u8]) -> Fake {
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
