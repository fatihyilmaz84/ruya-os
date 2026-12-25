//! The helper's steps for one accepted connection, over an injected [`Connection`], so every
//! step is tested on any host; `main.rs` has the Linux socket.
//!
//! 1. The peer must be `ruya-gamedata` (`SO_PEERCRED` uid equal to `wire::PEER_USER`'s; root is
//!    refused too): otherwise the answer is `not-the-peer` and nothing else happens, the request
//!    is not even received.
//! 2. One request of the wire's grammar with exactly its descriptors (an import two, a scan
//!    and a check one), all folders, else `bad-request`. There is no path and no other argument.
//! 3. The systems file read (`ruya-systems`; it decides what is a game, ADR-048 A16 point 3),
//!    else `no-systems`; an import or a check that names a system it does not is `bad-request`.
//! 4. The job ([`crate::import::run`]) on those folders, its messages sent as they come.
//!
//! The journal gets one line for the request ([`describe`]: codes and counts), and one per
//! problem of its first [`crate::limits::MAX_JOURNALLED_PROBLEMS`] (the problem, the file and the
//! entry as [`crate::names::shown`] makes them, and what a reader refused; RUY-1868), through the
//! `journal` it is given.

use std::io;

use ruya_systems::Systems;

use crate::import::{Ended, Sink};
use crate::problem::Refusal;
use crate::wire::{decode_request, encode, Message, Request, Wanted};
use ruya_ids::NEEDS_SYSTEM_DIR;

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

struct ConnectionSink<'a, C> {
    conn: &'a mut C,
    journal: &'a mut dyn FnMut(&str),
}

impl<C: Connection> Sink for ConnectionSink<'_, C> {
    fn send(&mut self, msg: &Message) -> io::Result<()> {
        self.conn.send(&encode(msg))
    }

    fn journal(&mut self, line: &str) {
        (self.journal)(line)
    }
}

/// One connection, all steps. `peer` is the uid of `wire::PEER_USER` (`None` when there is no
/// such user: then every peer is refused). `systems` is the systems file as the helper read it
/// (`None`: it could not). `job` runs the request on its descriptors (the drive's or the location's folder first,
/// then an import's staging folder) with those systems; it answers `None` when one is not a
/// folder. `journal` takes the job's journal lines ([`Sink::journal`]).
pub fn serve<C: Connection>(
    conn: &mut C,
    peer: Option<u32>,
    systems: Option<&Systems>,
    journal: &mut dyn FnMut(&str),
    job: impl FnOnce(Request, Vec<C::Fd>, &Systems, &mut dyn Sink) -> Option<io::Result<Ended>>,
) -> io::Result<Served> {
    let uid = conn.peer_uid();
    if uid.is_none() || uid != peer {
        return refuse(conn, Refusal::NotThePeer);
    }
    let received = conn.receive()?;
    let request = match decode_request(&received.data) {
        Ok(r) if !received.truncated && received.fds.len() == r.fds() => r,
        _ => return refuse(conn, Refusal::BadRequest),
    };
    let Some(systems) = systems else {
        return refuse(conn, Refusal::NoSystems);
    };
    let known = match &request {
        Request::Import {
            wanted: Wanted::Only(groups),
            ..
        } => groups.iter().all(|g| g.is_empty() || systems.contains(g)),
        Request::Check(sets) => sets
            .iter()
            .all(|s| s.folder == NEEDS_SYSTEM_DIR || systems.contains(&s.folder)),
        Request::Import { .. } | Request::Scan { .. } => true,
    };
    if !known {
        return refuse(conn, Refusal::BadRequest);
    }
    match job(
        request,
        received.fds,
        systems,
        &mut ConnectionSink {
            conn: &mut *conn,
            journal,
        },
    ) {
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
        Served::Job(Ended::Checked(d)) => format!(
            "checked: {} sets, {} refused, {} bytes read, {} files beside them",
            d.entries, d.problems, d.bytes, d.not_games
        ),
        Served::Job(Ended::Scanned(d)) => format!(
            "scanned: {} files, {} folders, {} not games, {} incomplete, {} problems",
            d.files, d.folders, d.not_games, d.incomplete, d.problems
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::problem::Failure;
    use crate::wire::{decode, encode_request, CheckSet, Done, ScanDone};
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

    fn systems() -> Systems {
        Systems::parse(
            "[[system]]\nid = \"nes\"\nname = \"N\"\nlibretro = \"L\"\n\
             [[system]]\nid = \"psx\"\nname = \"P\"\nlibretro = \"L\"\n",
        )
        .expect("the test's systems")
    }

    fn import() -> Vec<u8> {
        encode_request(&Request::Import {
            wanted: Wanted::Every,
            leave_out: false,
        })
    }

    /// One connection over `c`, the job answering `done` (and noting that it ran).
    fn serve_done(c: &mut Fake, peer: Option<u32>, systems: Option<&Systems>) -> (Served, bool) {
        let mut ran = false;
        let served = serve(c, peer, systems, &mut |_| {}, |_, _, _, _| {
            ran = true;
            Some(Ok(done()))
        })
        .expect("served");
        (served, ran)
    }

    #[test]
    fn a_peer_that_is_not_gamedata_is_refused_before_anything_is_read() {
        let s = systems();
        for uid in [Some(0), Some(1000), None] {
            let mut c = Fake::new(uid, import(), vec![3, 4]);
            let (served, ran) = serve_done(&mut c, Some(PEER), Some(&s));
            assert_eq!(served, Served::Refused(Refusal::NotThePeer), "{uid:?}");
            assert!(!c.received.get(), "the request is not even received");
            assert!(!ran);
            assert_eq!(c.sent, [Message::Refused(Refusal::NotThePeer)]);
        }
        // No such user: nobody is the peer.
        let mut c = Fake::new(Some(PEER), import(), vec![3, 4]);
        let (served, _) = serve_done(&mut c, None, Some(&s));
        assert_eq!(served, Served::Refused(Refusal::NotThePeer));
    }

    #[test]
    fn only_two_folder_descriptors_and_the_request_start_a_job() {
        let s = systems();
        let scan = encode_request(&Request::Scan { leave_out: false });
        for (data, fds) in [
            (import(), vec![3]),
            (import(), vec![3, 4, 5]),
            (scan.clone(), vec![3, 4]),
            (scan, vec![]),
            (vec![1, 1], vec![3, 4]),
            (vec![], vec![3, 4]),
        ] {
            let mut c = Fake::new(Some(PEER), data.clone(), fds.clone());
            let (served, ran) = serve_done(&mut c, Some(PEER), Some(&s));
            assert_eq!(
                served,
                Served::Refused(Refusal::BadRequest),
                "{data:?} {fds:?}"
            );
            assert!(!ran);
        }
        let mut c = Fake::new(Some(PEER), import(), vec![3, 4]);
        c.request.truncated = true;
        let (served, _) = serve_done(&mut c, Some(PEER), Some(&s));
        assert_eq!(served, Served::Refused(Refusal::BadRequest));
        // A descriptor that is not a folder.
        let mut c = Fake::new(Some(PEER), import(), vec![3, 4]);
        let served =
            serve(&mut c, Some(PEER), Some(&s), &mut |_| {}, |_, _, _, _| None).expect("served");
        assert_eq!(served, Served::Refused(Refusal::BadRequest));
    }

    #[test]
    fn the_job_gets_the_drive_then_the_staging_folder_and_sends_on_the_connection() {
        let s = systems();
        let mut c = Fake::new(Some(PEER), import(), vec![3, 4]);
        let mut journal = Vec::new();
        let served = serve(
            &mut c,
            Some(PEER),
            Some(&s),
            &mut |line| journal.push(line.to_owned()),
            |request, fds, _, sink| {
                assert_eq!(
                    request,
                    Request::Import {
                        wanted: Wanted::Every,
                        leave_out: false
                    }
                );
                assert_eq!(fds, [3, 4]);
                sink.journal("a problem");
                sink.send(&Message::Failed(Failure::NoSpace)).expect("send");
                Some(Ok(Ended::Failed(Failure::NoSpace)))
            },
        )
        .expect("served");
        assert_eq!(served, Served::Job(Ended::Failed(Failure::NoSpace)));
        assert_eq!(c.sent, [Message::Failed(Failure::NoSpace)]);
        assert_eq!(
            journal,
            ["a problem"],
            "the job's journal lines reach the journal"
        );
        assert_eq!(describe(&served), "failed: no-space");
    }

    /// ADR-048 A16 point 2: a scan comes with the drive's folder alone and runs with the systems.
    #[test]
    fn a_scan_gets_the_drive_alone() {
        let s = systems();
        let mut c = Fake::new(
            Some(PEER),
            encode_request(&Request::Scan { leave_out: false }),
            vec![3],
        );
        let served = serve(
            &mut c,
            Some(PEER),
            Some(&s),
            &mut |_| {},
            |request, fds, systems, _| {
                assert_eq!(request, Request::Scan { leave_out: false });
                assert_eq!(fds, [3]);
                assert!(systems.contains("psx"));
                Some(Ok(Ended::Scanned(ScanDone {
                    files: 3,
                    folders: 1,
                    not_games: 1,
                    incomplete: 0,
                    problems: 2,
                })))
            },
        )
        .expect("served");
        assert_eq!(
            describe(&served),
            "scanned: 3 files, 1 folders, 1 not games, 0 incomplete, 2 problems"
        );
    }

    /// A16 point 6: an import names systems.toml's groups ("" too) or is refused; without the
    /// systems file nothing runs.
    #[test]
    fn the_groups_are_the_systems_files_and_the_file_is_needed() {
        let s = systems();
        let only = |groups: &[&str]| {
            encode_request(&Request::Import {
                wanted: Wanted::Only(groups.iter().map(|g| g.to_string()).collect()),
                leave_out: false,
            })
        };
        let mut c = Fake::new(Some(PEER), only(&["nes", ""]), vec![3, 4]);
        assert_eq!(
            serve_done(&mut c, Some(PEER), Some(&s)),
            (done_served(), true)
        );
        let mut c = Fake::new(Some(PEER), only(&["nes", "n64"]), vec![3, 4]);
        let (served, ran) = serve_done(&mut c, Some(PEER), Some(&s));
        assert_eq!(served, Served::Refused(Refusal::BadRequest));
        assert!(!ran);
        for data in [
            import(),
            encode_request(&Request::Scan { leave_out: false }),
        ] {
            let fds = if data == import() {
                vec![3, 4]
            } else {
                vec![3]
            };
            let mut c = Fake::new(Some(PEER), data, fds);
            let (served, ran) = serve_done(&mut c, Some(PEER), None);
            assert_eq!(served, Served::Refused(Refusal::NoSystems));
            assert!(!ran);
            assert_eq!(c.sent, [Message::Refused(Refusal::NoSystems)]);
        }
    }

    /// ADR-048 A42.11: a check comes with one folder and names systems.toml's systems, or `needs-system`.
    #[test]
    fn a_check_gets_the_locations_folder_alone_and_known_systems() {
        let s = systems();
        let check = |folder: &str| {
            encode_request(&Request::Check(vec![CheckSet {
                folder: folder.into(),
                id: "ab".repeat(16),
            }]))
        };
        for (folder, fds, runs) in [
            ("nes", vec![3], true),
            (NEEDS_SYSTEM_DIR, vec![3], true),
            ("n64", vec![3], false),
            ("nes", vec![3, 4], false),
            ("nes", vec![], false),
        ] {
            let mut c = Fake::new(Some(PEER), check(folder), fds);
            let (served, ran) = serve_done(&mut c, Some(PEER), Some(&s));
            assert_eq!(ran, runs, "{folder}");
            assert_eq!(served == Served::Refused(Refusal::BadRequest), !runs);
        }
    }

    fn done_served() -> Served {
        Served::Job(done())
    }
}
