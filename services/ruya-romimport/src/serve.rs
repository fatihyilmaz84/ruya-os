//! The helper's steps for one accepted connection, over an injected [`Connection`], so every
//! step is tested on any host; `main.rs` has the Linux socket.
//!
//! 1. The peer must be `ruya-gamedata` (`SO_PEERCRED` uid equal to `wire::PEER_USER`'s; root is
//!    refused too): otherwise the answer is `not-the-peer` and nothing else happens, the request
//!    is not even received.
//! 2. One request of the wire's size with exactly two descriptors, both folders, else
//!    `bad-request`. There is no path and no other argument.
//! 3. The job ([`crate::import::run`]) on those two folders, its messages sent as they come.
//!
//! The journal gets one line ([`describe`]): codes and counts, never a name from the drive.

use std::io;

use crate::import::{Ended, Sink};
use crate::problem::Refusal;
use crate::wire::{decode_request, encode, Message, REQUEST_FDS};

/// One request as the socket gave it.
#[derive(Debug)]
pub struct Received<F> {
    pub data: Vec<u8>,
    /// The descriptors that came with it.
    pub fds: Vec<F>,
    /// The kernel cut the data or the descriptors short (`MSG_TRUNC`, `MSG_CTRUNC`).
    pub truncated: bool,
}

/// The accepted connection (the socket unit's `StandardInput=socket`).
pub trait Connection {
    type Fd;
    /// The peer's uid (`SO_PEERCRED`), `None` when it cannot be read.
    fn peer_uid(&self) -> Option<u32>;
    fn receive(&mut self) -> io::Result<Received<Self::Fd>>;
    fn send(&mut self, message: &[u8]) -> io::Result<()>;
}

/// What one connection got.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Served {
    Refused(Refusal),
    Job(Ended),
}

struct ConnectionSink<'a, C>(&'a mut C);

impl<C: Connection> Sink for ConnectionSink<'_, C> {
    fn send(&mut self, msg: &Message) -> io::Result<()> {
        self.0.send(&encode(msg))
    }
}

/// One connection, all steps. `peer` is the uid of `wire::PEER_USER` (`None` when there is no
/// such user: then every peer is refused). `job` runs the import on the drive's and the staging
/// folder's descriptors; it answers `None` when one is not a folder.
pub fn serve<C: Connection>(
    conn: &mut C,
    peer: Option<u32>,
    job: impl FnOnce(C::Fd, C::Fd, &mut dyn Sink) -> Option<io::Result<Ended>>,
) -> io::Result<Served> {
    let uid = conn.peer_uid();
    if uid.is_none() || uid != peer {
        return refuse(conn, Refusal::NotThePeer);
    }
    let received = conn.receive()?;
    if received.truncated
        || decode_request(&received.data).is_err()
        || received.fds.len() != REQUEST_FDS
    {
        return refuse(conn, Refusal::BadRequest);
    }
    let mut fds = received.fds.into_iter();
    let (Some(drive), Some(staging)) = (fds.next(), fds.next()) else {
        return refuse(conn, Refusal::BadRequest);
    };
    match job(drive, staging, &mut ConnectionSink(&mut *conn)) {
        None => refuse(conn, Refusal::BadRequest),
        Some(ended) => Ok(Served::Job(ended?)),
    }
}

fn refuse<C: Connection>(conn: &mut C, r: Refusal) -> io::Result<Served> {
    conn.send(&encode(&Message::Refused(r)))?;
    Ok(Served::Refused(r))
}

/// The journal line: codes and counts only.
pub fn describe(served: &Served) -> String {
    match served {
        Served::Refused(r) => format!("refused: {r}"),
        Served::Job(Ended::Failed(f)) => format!("failed: {f}"),
        Served::Job(Ended::Done(d)) => format!(
            "done: {} walked, {} entries, {} problems, {} bytes staged",
            d.walked, d.entries, d.problems, d.bytes
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::problem::Failure;
    use crate::wire::{decode, encode_request, Done};
    use std::cell::Cell;

    const PEER: u32 = 977;

    struct Fake {
        uid: Option<u32>,
        request: Received<u8>,
        received: Cell<bool>,
        sent: Vec<Message>,
    }

    impl Fake {
        fn new(uid: Option<u32>, data: Vec<u8>, fds: Vec<u8>) -> Fake {
            Fake {
                uid,
                request: Received {
                    data,
                    fds,
                    truncated: false,
                },
                received: Cell::new(false),
                sent: Vec::new(),
            }
        }
    }

    impl Connection for Fake {
        type Fd = u8;
        fn peer_uid(&self) -> Option<u32> {
            self.uid
        }
        fn receive(&mut self) -> io::Result<Received<u8>> {
            self.received.set(true);
            Ok(std::mem::replace(
                &mut self.request,
                Received {
                    data: vec![],
                    fds: vec![],
                    truncated: false,
                },
            ))
        }
        fn send(&mut self, m: &[u8]) -> io::Result<()> {
            self.sent
                .push(decode(m).expect("the helper sends the wire's grammar"));
            Ok(())
        }
    }

    fn done() -> Ended {
        Ended::Done(Done::default())
    }

    #[test]
    fn a_peer_that_is_not_gamedata_is_refused_before_anything_is_read() {
        for uid in [Some(0), Some(1000), None] {
            let mut c = Fake::new(uid, encode_request().to_vec(), vec![3, 4]);
            let mut ran = false;
            let served = serve(&mut c, Some(PEER), |_, _, _| {
                ran = true;
                Some(Ok(done()))
            })
            .expect("served");
            assert_eq!(served, Served::Refused(Refusal::NotThePeer), "{uid:?}");
            assert!(!c.received.get(), "the request is not even received");
            assert!(!ran);
            assert_eq!(c.sent, [Message::Refused(Refusal::NotThePeer)]);
        }
        // No such user: nobody is the peer.
        let mut c = Fake::new(Some(PEER), encode_request().to_vec(), vec![3, 4]);
        let served = serve(&mut c, None, |_, _, _| Some(Ok(done()))).expect("served");
        assert_eq!(served, Served::Refused(Refusal::NotThePeer));
    }

    #[test]
    fn only_two_folder_descriptors_and_the_request_start_a_job() {
        for (data, fds) in [
            (encode_request().to_vec(), vec![3]),
            (encode_request().to_vec(), vec![3, 4, 5]),
            (vec![1, 2], vec![3, 4]),
            (vec![], vec![3, 4]),
        ] {
            let mut c = Fake::new(Some(PEER), data, fds);
            let served = serve(&mut c, Some(PEER), |_, _, _| Some(Ok(done()))).expect("served");
            assert_eq!(served, Served::Refused(Refusal::BadRequest));
        }
        let mut c = Fake::new(Some(PEER), encode_request().to_vec(), vec![3, 4]);
        c.request.truncated = true;
        let served = serve(&mut c, Some(PEER), |_, _, _| Some(Ok(done()))).expect("served");
        assert_eq!(served, Served::Refused(Refusal::BadRequest));
        // A descriptor that is not a folder.
        let mut c = Fake::new(Some(PEER), encode_request().to_vec(), vec![3, 4]);
        let served = serve(&mut c, Some(PEER), |_, _, _| None).expect("served");
        assert_eq!(served, Served::Refused(Refusal::BadRequest));
    }

    #[test]
    fn the_job_gets_the_drive_then_the_staging_folder_and_sends_on_the_connection() {
        let mut c = Fake::new(Some(PEER), encode_request().to_vec(), vec![3, 4]);
        let served = serve(&mut c, Some(PEER), |drive, staging, sink| {
            assert_eq!((drive, staging), (3, 4));
            sink.send(&Message::Failed(Failure::NoSpace)).expect("send");
            Some(Ok(Ended::Failed(Failure::NoSpace)))
        })
        .expect("served");
        assert_eq!(served, Served::Job(Ended::Failed(Failure::NoSpace)));
        assert_eq!(c.sent, [Message::Failed(Failure::NoSpace)]);
        assert_eq!(describe(&served), "failed: no-space");
    }
}
