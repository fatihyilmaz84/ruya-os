//! The wire between `ruya-gamedata` and the ROM fetch helper `ruya-romfetch` (ADR-048 A14,
//! RUY-1417 and RUY-1423): everything both sides read or write, and nothing of the helper's
//! HTTPS stack, so `ruya-gamedata` links no HTTP or TLS code (`cargo tree -p ruya-gamedata`
//! holds no `ureq` or `rustls`).
//!
//! - [`request`]: the one-line request, `dat <system-id>` or `art <system-id> boxart|snap|title <title>`;
//! - [`table`]: the normalised identification table and its versioned, bounded encoding, which
//!   `ruya-gamedata` decodes and validates again;
//! - [`reply`]: the helper's answer on the connection, a header and the body in bounded chunks.
//!
//! The connection is `ruya-romfetch.socket`'s ([`SOCKET`], `SOCK_SEQPACKET`, `Accept=yes`), answered
//! only to [`PEER_USER`]. It carries one `dat` request, or a **session** of `art` requests (ADR-048
//! A35 points 1 and 2, RUY-1442): strictly one after the other, a request, its whole answer, the
//! next request, at most [`SESSION_REQUESTS`]; the helper takes no new one [`SESSION_TIME`] after
//! the connection began, or after [`SESSION_IDLE`] without one, and closes. A `dat` request is the
//! only one of its connection, and only an `art` request the grammar takes keeps it open.

use std::time::Duration;

pub mod reply;
pub mod request;
pub mod table;

/// The most `art` requests of one connection.
pub const SESSION_REQUESTS: usize = 64;
/// How long after the connection began the helper takes a new request. The unit's
/// `RuntimeMaxSec=3min` is this, one request's 120 s and 30 s for its vetting.
pub const SESSION_TIME: Duration = Duration::from_secs(30);
/// How long the helper waits for the next request.
pub const SESSION_IDLE: Duration = Duration::from_secs(10);

/// Where the helper's socket listens (`ruya-romfetch.socket`).
pub const SOCKET: &str = "/run/ruya-romfetch.sock";
/// The one user the helper answers (its `SO_PEERCRED` uid, looked up by name; root is refused too).
pub const PEER_USER: &str = "ruya-gamedata";
