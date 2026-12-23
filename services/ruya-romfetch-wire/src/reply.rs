//! The helper's reply to one request (RUY-1423): `SOCK_SEQPACKET` messages on the request's
//! connection, on which the next request may follow (a session, the crate's docs).
//!
//! 1. **One header message**, one ASCII line of at most `MAX_HEADER` bytes:
//!    `ok table <len>\n`, `ok webp <len>\n` or `error <word>\n` ([`Refusal`]).
//! 2. **After `ok`, the body** in messages of 1 to `CHUNK` bytes each, whose bytes in order
//!    are exactly `<len>` bytes: an identification table ([`crate::table::encode`], at most
//!    [`crate::table::MAX_TABLE_BYTES`]) or one canonical WebP that the helper vetted with
//!    `ruya-play-art` (at most [`MAX_WEBP`]).
//!
//! The body is `ruya_seqpacket::body`'s, the form every helper's wire shares. A header whose
//! `<len>` is over its kind's cap is refused. The reader does not trust a WebP for being called
//! one: `ruya-gamedata` makes `webp_header_ok`'s check with [`MAX_WEBP`] before it stores the
//! bytes (it decodes no network byte, ADR-048 A14 point 3).

use ruya_seqpacket::body::{header_line, parse_len, Body};
use ruya_seqpacket::WireError;

use crate::request::RequestError;
use crate::table::MAX_TABLE_BYTES;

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
    /// The server wants no more requests now, or cannot answer any (HTTP 403, 429 and 5xx,
    /// ADR-048 A35 point 4): asked again later, not now.
    TryLater,
    /// The server's answer broke a rule: any other status that is not 200 or 404 (a redirect included),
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
    const OWN: [Refusal; 9] = [
        Refusal::NotThePeer,
        Refusal::NotFound,
        Refusal::Unreachable,
        Refusal::Timeout,
        Refusal::TryLater,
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
            Refusal::TryLater => "try-later",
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

    /// The body it announces, none for a refusal.
    pub fn body(self) -> Option<Body> {
        match self {
            Header::Refused(_) => None,
            h => Some(Body::new(h.len())),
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
    let line = header_line(bytes)?;
    let words: Vec<&str> = line.split(' ').collect();
    match words.as_slice() {
        ["error", word] => Refusal::from_word(word)
            .map(Header::Refused)
            .ok_or(WireError("an unknown refusal")),
        ["ok", kind, len] => {
            let n = parse_len(len)?;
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

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_seqpacket::body::MAX_HEADER;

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
    fn only_an_ok_header_announces_a_body() {
        assert_eq!(Header::Webp(10).body().unwrap().next_len(), 10);
        assert!(Header::Refused(Refusal::Timeout).body().is_none());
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
