//! /usr/libexec/ruya-romfetch: the requests of `ruya-gamedata` on the one connection the socket unit
//! accepted (`ruya-romfetch.socket`, `Accept=yes`, `StandardInput=socket`), the steps of
//! `serve.rs`, one journal line per request, exit. It runs as `ruya-romfetch` with no capability and no bus,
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
    use std::path::Path;

    use rustix::process::{set_dumpable_behavior, DumpableBehavior};
    use ruya_romfetch::fetch::{valid_host, Client, Endpoint, Timeouts};
    use ruya_romfetch::serve::{describe, serve, Helper, Served};
    use ruya_romfetch_wire::PEER_USER;
    use ruya_seqpacket::serve::Stdin;
    use ruya_systems::{Systems, SYSTEMS_FILE};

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
        let helper = Helper {
            // The one peer answered is the collection's user, looked up by name, never assumed.
            peer: ruya_users::uid_of(PEER_USER),
            systems: systems.as_ref(),
            fetch: &client,
            clock: &std::time::Instant::now,
        };
        let mut log = |served: &Served| eprintln!("ruya-romfetch: {}", describe(served));
        match serve(&mut Stdin::default(), &helper, &mut log) {
            Ok(()) => 0,
            Err(err) => {
                eprintln!("ruya-romfetch: the connection failed ({:?})", err.kind());
                1
            }
        }
    }
}
