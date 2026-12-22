//! The picture helper's steps for one accepted connection (ADR-063 points 1 to 4, RUY-2108), over
//! an injected [`Connection`], so each is tested on any host; `main.rs` has the Linux socket. The
//! wire is `ruya_artvet_wire`'s.
//!
//! 1. The peer must be `ruya-library` (`SO_PEERCRED`; root is refused too): otherwise the answer
//!    is `error not-the-peer` and the request is not read.
//! 2. One request line with a known role and a length within that role's cap, then `ready`;
//!    otherwise `error bad-request`, and no byte of a source is read.
//! 3. The source, exactly that long, no descriptor with it; otherwise `error bad-request`.
//! 4. `ruya_play_art::vet_role`: the WebP, or `error bad-image`.
//!
//! The process opens no file and starts no program. Its journal line ([`describe`]) has the role,
//! the sizes and the outcome; it knows nothing else about the picture.

use std::io;

use ruya_artvet_wire::{Answer, Refusal, Request};
use ruya_play_art::Role;
use ruya_seqpacket::body::{Body, MAX_HEADER};
use ruya_seqpacket::serve::Connection;

/// What one connection got.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Served {
    Webp {
        role: Role,
        source: usize,
        webp: usize,
    },
    Refused {
        /// The request, when it parsed.
        request: Option<Request>,
        refusal: Refusal,
        /// Why, for the journal: the vetting's code or the rule that was broken.
        detail: &'static str,
    },
}

/// One connection, all steps. `peer` is the uid of `PEER_USER` (`None` when there is no such
/// user: then every peer is refused).
pub fn serve(conn: &mut impl Connection, peer: Option<u32>) -> io::Result<Served> {
    if !conn.peer_is(peer) {
        return refuse(conn, None, Refusal::NotThePeer, "");
    }
    let Some(line) = conn.receive(MAX_HEADER)?.plain() else {
        return refuse(conn, None, Refusal::BadRequest, NOT_PLAIN);
    };
    let request = match Request::parse(&line) {
        Ok(request) => request,
        Err(e) => return refuse(conn, None, Refusal::BadRequest, e.0),
    };
    conn.send(&Answer::Ready.line())?;

    let mut body = Body::new(request.len);
    while !body.is_complete() {
        let Some(chunk) = conn.receive(body.next_len())?.plain() else {
            return refuse(conn, Some(request), Refusal::BadRequest, NOT_PLAIN);
        };
        if let Err(e) = body.push(&chunk) {
            return refuse(conn, Some(request), Refusal::BadRequest, e.0);
        }
    }
    let source = body.finish().map_err(io::Error::other)?;

    let role = request.role;
    match ruya_play_art::vet_role(role, &source) {
        Ok(webp) if webp.len() <= role.limits().max_webp => {
            conn.send_with_body(&Answer::Webp(webp.len()).line(), &webp)?;
            Ok(Served::Webp {
                role,
                source: source.len(),
                webp: webp.len(),
            })
        }
        Ok(_) => refuse(
            conn,
            Some(request),
            Refusal::BadImage,
            "its WebP is over the role's cap",
        ),
        Err(r) => refuse(conn, Some(request), Refusal::BadImage, r.code),
    }
}

const NOT_PLAIN: &str = "a message was cut or came with a descriptor";

fn refuse(
    conn: &mut impl Connection,
    request: Option<Request>,
    refusal: Refusal,
    detail: &'static str,
) -> io::Result<Served> {
    conn.send(&Answer::Refused(refusal).line())?;
    Ok(Served::Refused {
        request,
        refusal,
        detail,
    })
}

/// The journal line.
pub fn describe(served: &Served) -> String {
    match served {
        Served::Webp { role, source, webp } => {
            format!("{}: {source} bytes to a webp of {webp} bytes", role.name())
        }
        Served::Refused {
            request,
            refusal,
            detail,
        } => {
            let mut line = format!("refused: {}", refusal.as_str());
            if let Some(r) = request {
                line = format!("{}: {} bytes {line}", r.role.name(), r.len);
            }
            if !detail.is_empty() {
                line.push_str(&format!(" ({detail})"));
            }
            line
        }
    }
}
