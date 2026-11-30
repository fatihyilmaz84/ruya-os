//! /usr/libexec/ruya-romfetch: one request of `ruya-gamedata` on the connection the socket unit
//! accepted (`ruya-romfetch.socket`, `Accept=yes`, `StandardInput=socket`), the steps of
//! `serve.rs`, one journal line, exit. It runs as `ruya-romfetch` with no capability and no bus,
//! with network access only to the hosts its unit passes as arguments (`ruya-romfetch@.service`,
//! ADR-048 A14). It starts no program and is not dumpable (`image/security-baseline.json`
//! `no_exec`, held by `scripts/lint-private-state.ps1` rule 7).
//!
//! Usage (the unit's ExecStart): `ruya-romfetch <host>...`, the host allow-list.

fn main() {
    #[cfg(target_os = "linux")]
    std::process::exit(linux::run());
    #[cfg(not(target_os = "linux"))]
    {
        eprintln!("ruya-romfetch: Linux only");
        std::process::exit(1);
    }
}

#[cfg(target_os = "linux")]
mod linux {
    use std::io;
    use std::os::fd::{AsFd, BorrowedFd};
    use std::path::Path;

    use rustix::process::{set_dumpable_behavior, DumpableBehavior};
    use ruya_romfetch::fetch::{valid_host, Client, Endpoint, Timeouts};
    use ruya_romfetch::serve::{describe, serve, Connection, Received};
    use ruya_romfetch_wire::PEER_USER;
    use ruya_systems::{Systems, SYSTEMS_FILE};

    /// Room for one descriptor, so a request that brings any is seen (and refused).
    const MAX_FDS: usize = 1;

    pub fn run() -> i32 {
        // No core dump of the downloaded bytes, and no peer of the same uid opens /proc/<pid>/mem.
        let _ = set_dumpable_behavior(DumpableBehavior::NotDumpable);
        let hosts: Vec<String> = std::env::args().skip(1).collect();
        let endpoint = if hosts.is_empty() || !hosts.iter().all(|h| valid_host(h)) {
            eprintln!("ruya-romfetch: the unit's host allow-list is empty or not plain host names");
            Endpoint::closed()
        } else {
            Endpoint::system(hosts).unwrap_or_else(|e| {
                eprintln!("ruya-romfetch: the CA bundle is unusable ({:?})", e.kind());
                Endpoint::closed()
            })
        };
        let systems = Systems::read(Path::new(SYSTEMS_FILE))
            .map_err(|e| eprintln!("ruya-romfetch: {e}"))
            .ok();
        let client = Client::new(endpoint, Timeouts::NAMED);
        let stdin = io::stdin();
        let mut conn = Socket { fd: stdin.as_fd() };
        // The one peer answered is the collection's user, looked up by name, never assumed.
        match serve(
            &mut conn,
            ruya_users::uid_of(PEER_USER),
            systems.as_ref(),
            &client,
        ) {
            Ok(served) => {
                eprintln!("ruya-romfetch: {}", describe(&served));
                0
            }
            Err(err) => {
                eprintln!("ruya-romfetch: the connection failed ({:?})", err.kind());
                1
            }
        }
    }

    /// The accepted connection on stdin.
    struct Socket<'a> {
        fd: BorrowedFd<'a>,
    }

    impl Connection for Socket<'_> {
        fn peer_uid(&self) -> Option<u32> {
            ruya_seqpacket::peer_uid(self.fd)
        }

        fn receive(&mut self, max: usize) -> io::Result<Received> {
            // The descriptors are counted and closed here.
            let msg = ruya_seqpacket::receive(self.fd, max, MAX_FDS)?;
            Ok(Received {
                data: msg.data,
                fds: msg.fds.len(),
                truncated: msg.truncated,
            })
        }

        fn send(&mut self, message: &[u8]) -> io::Result<()> {
            ruya_seqpacket::send(self.fd, message)
        }
    }
}
