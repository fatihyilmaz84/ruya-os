//! A header line and a body in bounded chunks: how a helper's wire carries more bytes than one
//! message holds (RUY-1423; one copy for every wire since RUY-2108). The header is the wire's own
//! line and says the body's length ([`header_line`], [`parse_len`]); the body follows in messages
//! of 1 to [`CHUNK`] bytes ([`chunks`]) whose bytes in order are exactly that many ([`Body`]).
//!
//! Seqpacket chunks, not a descriptor: the reader keeps a plain cap per message and per body and
//! needs no memfd seals to know the bytes cannot change under it. A chunk past the length or an
//! empty one, and a body that ends short (the connection closed early) are refused.

use crate::WireError;

/// The longest header line, with its `\n`.
pub const MAX_HEADER: usize = 64;
/// The most body bytes in one message (well under the kernel's default socket buffer, 208 KiB).
pub const CHUNK: usize = 64 * 1024;

/// The one line of a header message, without its `\n`.
pub fn header_line(bytes: &[u8]) -> Result<&str, WireError> {
    if bytes.len() > MAX_HEADER {
        return Err(WireError("the header is over its cap"));
    }
    std::str::from_utf8(bytes)
        .ok()
        .and_then(|s| s.strip_suffix('\n'))
        .filter(|s| !s.contains('\n'))
        .ok_or(WireError("the header is not one line"))
}

/// A body's length of at least 1 in its one spelling: digits only, so no sign, no space and no
/// leading zero. Its cap is the wire's to check.
pub fn parse_len(word: &str) -> Result<usize, WireError> {
    let not_a_number = WireError("the length is not a number");
    if word.is_empty() || !word.bytes().all(|b| b.is_ascii_digit()) || word.starts_with('0') {
        return Err(not_a_number);
    }
    word.parse().map_err(|_| not_a_number)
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
    /// A body of `want` bytes, a length the wire has checked against its cap.
    pub fn new(want: usize) -> Body {
        Body {
            want,
            bytes: Vec::with_capacity(want),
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

/// The header and size check of a WebP from a helper, whose reader decodes nothing: at most `max`
/// bytes, and its container header holds (`RIFF`, its size field equal to the bytes after it,
/// `WEBP`).
pub fn webp_header_ok(bytes: &[u8], max: usize) -> bool {
    bytes.len() >= 12
        && bytes.len() <= max
        && &bytes[0..4] == b"RIFF"
        && &bytes[8..12] == b"WEBP"
        && u32::from_le_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]) as usize + 8 == bytes.len()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_header_is_one_short_line_and_a_length_has_one_spelling() {
        assert_eq!(header_line(b"ok webp 7\n"), Ok("ok webp 7"));
        let long = vec![b'x'; MAX_HEADER + 1];
        for off in [&b""[..], b"ok", b"ok\n\n", b"\xff\n", &long] {
            assert!(header_line(off).is_err(), "{off:?}");
        }
        assert_eq!(parse_len("70"), Ok(70));
        for off in [
            "",
            "0",
            "07",
            "+7",
            "-7",
            " 7",
            "7 ",
            "0x7",
            "99999999999999999999999",
        ] {
            assert!(parse_len(off).is_err(), "{off:?}");
        }
    }

    #[test]
    fn a_body_is_exactly_its_announced_length() {
        let data: Vec<u8> = (0..(2 * CHUNK + 5)).map(|i| i as u8).collect();
        let mut body = Body::new(data.len());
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
    }

    #[test]
    fn a_short_or_long_body_or_an_empty_chunk_is_refused() {
        // Short: the connection closed after part of the body.
        let mut body = Body::new(10);
        body.push(&[1; 9]).unwrap();
        assert!(!body.is_complete());
        assert!(body.finish().is_err());
        // Long: a chunk past the length.
        let mut body = Body::new(10);
        body.push(&[1; 6]).unwrap();
        assert!(body.push(&[1; 5]).is_err());
        // A chunk over CHUNK even inside the length.
        let mut body = Body::new(CHUNK + 1);
        assert!(body.push(&vec![0; CHUNK + 1]).is_err());
        // An empty message is the end of the connection, never a chunk.
        let mut body = Body::new(3);
        assert!(body.push(&[]).is_err());
    }

    #[test]
    fn a_webp_header_is_checked_with_its_size() {
        let mut webp = b"RIFF\x04\x00\x00\x00WEBP".to_vec();
        assert!(webp_header_ok(&webp, 12));
        assert!(!webp_header_ok(&webp, 11), "over the cap");
        webp.push(0);
        assert!(
            !webp_header_ok(&webp, 100),
            "a size field that is not the length"
        );
        assert!(!webp_header_ok(b"RIFF\x04\x00\x00\x00WEBQ", 100));
        assert!(!webp_header_ok(b"\x89PNG\r\n\x1a\n\0\0\0\0", 100));
        assert!(!webp_header_ok(b"RIFF", 100));
    }
}
