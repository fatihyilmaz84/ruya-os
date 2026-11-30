//! The helper's reply to one request (RUY-1423): `SOCK_SEQPACKET` messages on the request's
//! connection, then the helper closes it.
//!
//! 1. **One header message**, one ASCII line of at most [`MAX_HEADER`] bytes:
//!    `ok table <len>\n`, `ok webp <len>\n` or `error <word>\n` ([`Refusal`]).
//! 2. **After `ok`, the body** in messages of 1 to [`CHUNK`] bytes each, whose bytes in order
//!    are exactly `<len>` bytes: an identification table ([`crate::table::encode`], at most
//!    [`crate::table::MAX_TABLE_BYTES`]) or one canonical WebP that the helper vetted with
//!    `ruya-play-art` (at most [`MAX_WEBP`]).
//!
//! Seqpacket chunks, not a descriptor: the reader keeps a plain cap per message and per body
//! ([`Body`]), and needs no memfd seals to know the bytes cannot change under it. A header
//! whose `<len>` is over its kind's cap, a chunk past `<len>` or an empty one, and a body that
//! ends short (the connection closed early) are refused. The reader does not trust a WebP for
//! being called one: [`webp_header_ok`] is the header and size check `ruya-gamedata` makes
//! before it stores the bytes (it decodes no network byte, ADR-048 A14 point 3).

use ruya_seqpacket::WireError;

use crate::request::RequestError;
use crate::table::MAX_TABLE_BYTES;

/// The longest header line, with its `\n`.
pub const MAX_HEADER: usize = 64;
/// The most body bytes in one message (well under the kernel's default socket buffer, 208 KiB).
pub const CHUNK: usize = 64 * 1024;
/// The largest vetted WebP (a lossless thumbnail of at most `ruya_play_art::THUMBNAIL_SIDE`
/// pixels a side is at most about 4 MiB).
pub const MAX_WEBP: usize = 8 * 1024 * 1024;

/// Why a request got no body: the word after `error`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// The peer is not [`crate::PEER_USER`] (nothing was read).
    NotThePeer,
    /// The request is off its grammar ([`RequestError`]'s words).
    Request(RequestError),
    /// The server has no such file (HTTP 404): a title without that thumbnail.
    NotFound,
    /// No answer: the name did not resolve, the connection or the TLS handshake failed.
    Unreachable,
    /// A connect, receive or overall timeout passed.
    Timeout,
    /// The server's answer broke a rule: a status that is not 200 or 404 (a redirect included),
    /// a Content-Encoding, a body over its cap (declared or streamed) or shorter than declared.
    BadAnswer,
    /// The dat was refused whole (`ruya-romfetch`'s `dat::parse`).
    BadDat,
    /// The image was refused by the vetting (`ruya_play_art::vet_thumbnail`).
    BadImage,
    /// The helper could not work: its systems file or CA bundle unreadable, or a URL outside its
    /// unit's host allow-list (its journal line says which).
    Failed,
}

impl Refusal {
    const OWN: [Refusal; 8] = [
        Refusal::NotThePeer,
        Refusal::NotFound,
        Refusal::Unreachable,
        Refusal::Timeout,
        Refusal::BadAnswer,
        Refusal::BadDat,
        Refusal::BadImage,
        Refusal::Failed,
    ];
    const REQUEST: [RequestError; 4] = [
        RequestError::BadRequest,
        RequestError::UnknownSystem,
        RequestError::NoDat,
        RequestError::BadTitle,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Refusal::NotThePeer => "not-the-peer",
            Refusal::Request(e) => e.as_str(),
            Refusal::NotFound => "not-found",
            Refusal::Unreachable => "unreachable",
            Refusal::Timeout => "timeout",
            Refusal::BadAnswer => "bad-answer",
            Refusal::BadDat => "bad-dat",
            Refusal::BadImage => "bad-image",
            Refusal::Failed => "failed",
        }
    }

    pub fn from_word(word: &str) -> Option<Refusal> {
        Refusal::OWN
            .into_iter()
            .chain(Refusal::REQUEST.into_iter().map(Refusal::Request))
            .find(|r| r.as_str() == word)
    }
}

impl std::fmt::Display for Refusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}

/// The first message of a reply.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Header {
    /// A table of this many bytes follows.
    Table(usize),
    /// A WebP of this many bytes follows.
    Webp(usize),
    /// Nothing follows.
    Refused(Refusal),
}

impl Header {
    /// The body's length, 0 for a refusal.
    pub fn len(self) -> usize {
        match self {
            Header::Table(n) | Header::Webp(n) => n,
            Header::Refused(_) => 0,
        }
    }

    /// True for a refusal (no body).
    pub fn is_empty(self) -> bool {
        self.len() == 0
    }
}

/// The header's line.
pub fn encode_header(header: Header) -> Vec<u8> {
    match header {
        Header::Table(n) => format!("ok table {n}\n"),
        Header::Webp(n) => format!("ok webp {n}\n"),
        Header::Refused(r) => format!("error {r}\n"),
    }
    .into_bytes()
}

/// The header of a reply's first message, with its kind's cap checked.
pub fn decode_header(bytes: &[u8]) -> Result<Header, WireError> {
    if bytes.len() > MAX_HEADER {
        return Err(WireError("the header is over its cap"));
    }
    let line = std::str::from_utf8(bytes)
        .ok()
        .and_then(|s| s.strip_suffix('\n'))
        .filter(|s| !s.contains('\n'))
        .ok_or(WireError("the header is not one line"))?;
    let words: Vec<&str> = line.split(' ').collect();
    match words.as_slice() {
        ["error", word] => Refusal::from_word(word)
            .map(Header::Refused)
            .ok_or(WireError("an unknown refusal")),
        ["ok", kind, len] => {
            // Digits only: no sign, no space, no leading zero.
            if len.is_empty() || !len.bytes().all(|b| b.is_ascii_digit()) || len.starts_with('0') {
                return Err(WireError("the length is not a number"));
            }
            let n: usize = len
                .parse()
                .map_err(|_| WireError("the length is not a number"))?;
            match *kind {
                "table" if n <= MAX_TABLE_BYTES => Ok(Header::Table(n)),
                "webp" if n <= MAX_WEBP => Ok(Header::Webp(n)),
                "table" | "webp" => Err(WireError("the body is over its cap")),
                _ => Err(WireError("an unknown kind")),
            }
        }
        _ => Err(WireError("off the header grammar")),
    }
}

/// The body's messages, each at most [`CHUNK`] bytes.
pub fn chunks(body: &[u8]) -> std::slice::Chunks<'_, u8> {
    body.chunks(CHUNK)
}

/// A body being received: the header's length is the cap and the promise.
#[derive(Debug)]
pub struct Body {
    want: usize,
    bytes: Vec<u8>,
}

impl Body {
    /// The body a header announced (none for a refusal).
    pub fn of(header: Header) -> Option<Body> {
        match header {
            Header::Refused(_) => None,
            h => Some(Body {
                want: h.len(),
                bytes: Vec::with_capacity(h.len()),
            }),
        }
    }

    /// The most bytes the next message may hold (a receive's buffer).
    pub fn next_len(&self) -> usize {
        (self.want - self.bytes.len()).min(CHUNK)
    }

    /// True once every announced byte arrived.
    pub fn is_complete(&self) -> bool {
        self.bytes.len() == self.want
    }

    /// One message of the body.
    pub fn push(&mut self, message: &[u8]) -> Result<(), WireError> {
        if message.is_empty() {
            return Err(WireError("an empty chunk (the connection closed early?)"));
        }
        if message.len() > self.next_len() {
            return Err(WireError("a chunk past the announced length"));
        }
        self.bytes.extend_from_slice(message);
        Ok(())
    }

    /// The whole body, or why not: it ended short.
    pub fn finish(self) -> Result<Vec<u8>, WireError> {
        if self.is_complete() {
            Ok(self.bytes)
        } else {
            Err(WireError("the body ended short"))
        }
    }
}

/// A WebP's container header holds: `RIFF`, its size field equal to the bytes after it, `WEBP`.
/// The size and header check of a WebP from the helper (`ruya-gamedata` decodes nothing).
pub fn webp_header_ok(bytes: &[u8]) -> bool {
    bytes.len() >= 12
        && bytes.len() <= MAX_WEBP
        && &bytes[0..4] == b"RIFF"
        && &bytes[8..12] == b"WEBP"
        && u32::from_le_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]) as usize + 8 == bytes.len()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_header_reads_back() {
        let mut all = vec![
            Header::Table(1),
            Header::Table(MAX_TABLE_BYTES),
            Header::Webp(12),
            Header::Webp(MAX_WEBP),
        ];
        all.extend(Refusal::OWN.into_iter().map(Header::Refused));
        all.extend(
            Refusal::REQUEST
                .into_iter()
                .map(|e| Header::Refused(Refusal::Request(e))),
        );
        for h in all {
            let line = encode_header(h);
            assert!(line.len() <= MAX_HEADER, "{h:?}");
            assert_eq!(decode_header(&line), Ok(h), "{h:?}");
        }
        assert_eq!(encode_header(Header::Table(7)), b"ok table 7\n");
        assert_eq!(
            encode_header(Header::Refused(Refusal::NotFound)),
            b"error not-found\n"
        );
        assert_eq!(
            encode_header(Header::Refused(Refusal::Request(RequestError::BadTitle))),
            b"error bad-title\n"
        );
    }

    #[test]
    fn a_header_over_its_cap_or_off_the_grammar_is_refused() {
        for line in [
            format!("ok table {}\n", MAX_TABLE_BYTES + 1),
            format!("ok webp {}\n", MAX_WEBP + 1),
            "ok table 0\n".into(),
            "ok table 007\n".into(),
            "ok table -1\n".into(),
            "ok table +1\n".into(),
            "ok table 1 \n".into(),
            "ok table  1\n".into(),
            "ok png 10\n".into(),
            "ok table 99999999999999999999999\n".into(),
            "ok table 1".into(),
            "ok table 1\n\n".into(),
            "error\n".into(),
            "error nope\n".into(),
            "error not-found extra\n".into(),
            "OK table 1\n".into(),
            "".into(),
            format!("error {}\n", "x".repeat(MAX_HEADER)),
        ] {
            assert!(decode_header(line.as_bytes()).is_err(), "{line:?}");
        }
    }

    #[test]
    fn a_body_is_exactly_its_announced_length() {
        let data: Vec<u8> = (0..(2 * CHUNK + 5)).map(|i| i as u8).collect();
        let mut body = Body::of(Header::Table(data.len())).unwrap();
        let parts: Vec<&[u8]> = chunks(&data).collect();
        assert_eq!(parts.len(), 3);
        assert!(parts.iter().all(|p| p.len() <= CHUNK));
        let mut pushed = 0;
        for p in parts {
            assert_eq!(body.next_len(), (data.len() - pushed).min(CHUNK));
            body.push(p).unwrap();
            pushed += p.len();
        }
        assert!(body.is_complete());
        assert_eq!(body.finish().unwrap(), data);
        assert!(Body::of(Header::Refused(Refusal::Timeout)).is_none());
    }

    #[test]
    fn a_short_or_long_body_or_an_empty_chunk_is_refused() {
        // Short: the connection closed after part of the body.
        let mut body = Body::of(Header::Webp(10)).unwrap();
        body.push(&[1; 9]).unwrap();
        assert!(!body.is_complete());
        assert!(body.finish().is_err());
        // Long: a chunk past the length.
        let mut body = Body::of(Header::Webp(10)).unwrap();
        body.push(&[1; 6]).unwrap();
        assert!(body.push(&[1; 5]).is_err());
        // A chunk over CHUNK even inside the length.
        let mut body = Body::of(Header::Table(CHUNK + 1)).unwrap();
        assert!(body.push(&vec![0; CHUNK + 1]).is_err());
        // An empty message is the end of the connection, never a chunk.
        let mut body = Body::of(Header::Table(3)).unwrap();
        assert!(body.push(&[]).is_err());
    }

    #[test]
    fn a_webp_header_is_checked_with_its_size() {
        let mut webp = b"RIFF\x04\x00\x00\x00WEBP".to_vec();
        assert!(webp_header_ok(&webp));
        webp.push(0);
        assert!(
            !webp_header_ok(&webp),
            "a size field that is not the length"
        );
        assert!(!webp_header_ok(b"RIFF\x04\x00\x00\x00WEBQ"));
        assert!(!webp_header_ok(b"\x89PNG\r\n\x1a\n\0\0\0\0"));
        assert!(!webp_header_ok(b"RIFF"));
    }

    #[test]
    fn every_word_is_distinct() {
        let words: Vec<&str> = Refusal::OWN
            .into_iter()
            .chain(Refusal::REQUEST.into_iter().map(Refusal::Request))
            .map(Refusal::as_str)
            .collect();
        let mut sorted = words.clone();
        sorted.sort_unstable();
        sorted.dedup();
        assert_eq!(sorted.len(), words.len(), "{words:?}");
    }
}
