//! The wire between `ruya-library` and the picture helper `ruya-artvet` (ADR-063 points 1 and 3,
//! RUY-2108): one picture per connection of `ruya-artvet.socket` ([`SOCKET`], `SOCK_SEQPACKET`,
//! `Accept=yes`), bytes both ways, never a path or a descriptor. Answered only to [`PEER_USER`].
//!
//! 1. The client sends **one request line**, `<role> <len>\n` ([`Request`]): a role's name and
//!    the source's length, at most the role's cap.
//! 2. The helper answers `ready\n`, or `error <word>\n` ([`Refusal`]) and nothing more.
//! 3. The client sends the source in the chunks of `ruya_seqpacket::body`.
//! 4. The helper answers `ok webp <len>\n` and the WebP in chunks, or `error <word>\n`, and closes
//!    the connection.
//!
//! `ready` is there so that the client can tell a helper that never ran (the socket's connection
//! limit, a unit that did not start) from one that fell over the picture: [`client::NoPicture`].

pub mod client;

use ruya_play_art::Role;
use ruya_seqpacket::body::{header_line, parse_len};
use ruya_seqpacket::WireError;

/// Where the helper's socket listens (`ruya-artvet.socket`).
pub const SOCKET: &str = "/run/ruya-artvet.sock";
/// The one user the helper answers (its `SO_PEERCRED` uid, looked up by name; root is refused too).
pub const PEER_USER: &str = "ruya-library";

/// The request line.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Request {
    pub role: Role,
    /// The source's length in bytes: 1 to the role's `max_bytes`.
    pub len: usize,
}

impl Request {
    pub fn line(self) -> Vec<u8> {
        format!("{} {}\n", self.role.name(), self.len).into_bytes()
    }

    /// The request of a line with a known role and a length within that role's cap.
    pub fn parse(bytes: &[u8]) -> Result<Request, WireError> {
        let (role, len) = header_line(bytes)?
            .split_once(' ')
            .ok_or(WireError("off the request grammar"))?;
        let role = Role::from_name(role).ok_or(WireError("an unknown role"))?;
        let len = parse_len(len)?;
        if len > role.limits().max_bytes {
            return Err(WireError("the source is over its role's cap"));
        }
        Ok(Request { role, len })
    }
}

/// Why there is no WebP: the word after `error`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// The peer is not [`PEER_USER`] (nothing was read).
    NotThePeer,
    /// The request or its source is off this wire.
    BadRequest,
    /// The vetting refused the picture (`ruya_play_art::vet_role`; the helper's journal has the code).
    BadImage,
}

impl Refusal {
    pub const ALL: [Refusal; 3] = [Refusal::NotThePeer, Refusal::BadRequest, Refusal::BadImage];

    pub fn as_str(self) -> &'static str {
        match self {
            Refusal::NotThePeer => "not-the-peer",
            Refusal::BadRequest => "bad-request",
            Refusal::BadImage => "bad-image",
        }
    }
}

/// A header message of the helper.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Answer {
    /// The request holds: send the source.
    Ready,
    /// A WebP of this many bytes follows.
    Webp(usize),
    Refused(Refusal),
}

impl Answer {
    pub fn line(self) -> Vec<u8> {
        match self {
            Answer::Ready => "ready\n".to_owned(),
            Answer::Webp(n) => format!("ok webp {n}\n"),
            Answer::Refused(r) => format!("error {}\n", r.as_str()),
        }
        .into_bytes()
    }

    /// The answer of a message about a picture of `role`: a WebP's length is within its cap.
    pub fn parse(bytes: &[u8], role: Role) -> Result<Answer, WireError> {
        let line = header_line(bytes)?;
        if line == "ready" {
            return Ok(Answer::Ready);
        }
        if let Some(word) = line.strip_prefix("error ") {
            return Refusal::ALL
                .into_iter()
                .find(|r| r.as_str() == word)
                .map(Answer::Refused)
                .ok_or(WireError("an unknown refusal"));
        }
        let len = line
            .strip_prefix("ok webp ")
            .ok_or(WireError("off the answer grammar"))?;
        let len = parse_len(len)?;
        if len > role.limits().max_webp {
            return Err(WireError("the WebP is over its role's cap"));
        }
        Ok(Answer::Webp(len))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_seqpacket::body::MAX_HEADER;

    const ICON: Role = Role::FlatpakIcon;

    #[test]
    fn a_request_reads_back_and_one_off_the_grammar_or_over_the_cap_is_refused() {
        let cap = ICON.limits().max_bytes;
        for role in Role::ALL {
            for len in [1, role.limits().max_bytes] {
                let request = Request { role, len };
                assert!(request.line().len() <= MAX_HEADER);
                assert_eq!(Request::parse(&request.line()), Ok(request));
            }
        }
        assert_eq!(
            Request {
                role: ICON,
                len: 70
            }
            .line(),
            b"flatpak-icon 70\n"
        );
        for line in [
            format!("flatpak-icon {}\n", cap + 1),
            "flatpak-icon 0\n".into(),
            "flatpak-icon 1".into(),
            "flatpak-icon  1\n".into(),
            "flatpak-icon 1 2\n".into(),
            "flatpak-icon\n".into(),
            "steam-cover 1\n".into(),
            "/etc/passwd 1\n".into(),
            "".into(),
        ] {
            assert!(Request::parse(line.as_bytes()).is_err(), "{line:?}");
        }
    }

    #[test]
    fn an_answer_reads_back_and_a_webp_over_the_cap_is_refused() {
        let cap = ICON.limits().max_webp;
        let mut all = vec![Answer::Ready, Answer::Webp(1), Answer::Webp(cap)];
        all.extend(Refusal::ALL.map(Answer::Refused));
        for answer in all {
            assert!(answer.line().len() <= MAX_HEADER);
            assert_eq!(Answer::parse(&answer.line(), ICON), Ok(answer));
        }
        assert_eq!(
            Answer::Refused(Refusal::BadImage).line(),
            b"error bad-image\n"
        );
        for line in [
            format!("ok webp {}\n", cap + 1),
            "ok webp 0\n".into(),
            "ok png 5\n".into(),
            "ok 5\n".into(),
            "ready \n".into(),
            "error\n".into(),
            "error nope\n".into(),
            "".into(),
        ] {
            assert!(Answer::parse(line.as_bytes(), ICON).is_err(), "{line:?}");
        }
    }
}
