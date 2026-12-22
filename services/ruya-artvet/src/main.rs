//! /usr/libexec/ruya-artvet: one picture of `ruya-library` on the connection the socket unit
//! accepted (`ruya-artvet.socket`, `Accept=yes`, `StandardInput=socket`), the steps of `lib.rs`,
//! one journal line, exit (`ruya-artvet@.service`, ADR-063). It runs as `ruya-artvet` with no
//! capability, bus, network or file; it starts no program and is not dumpable
//! (`image/security-baseline.json` `no_exec`, held by `scripts/lint-private-state.ps1` rule 7).

fn main() {
    #[cfg(target_os = "linux")]
    std::process::exit(linux::run());
    #[cfg(not(target_os = "linux"))]
    {
        eprintln!("ruya-artvet: Linux only");
        std::process::exit(1);
    }
}

#[cfg(target_os = "linux")]
mod linux {
    use rustix::process::{set_dumpable_behavior, DumpableBehavior};
    use ruya_artvet::{describe, serve};
    use ruya_artvet_wire::PEER_USER;
    use ruya_seqpacket::serve::Stdin;

    pub fn run() -> i32 {
        // No core dump of the picture, and no peer of the same uid opens /proc/<pid>/mem.
        let _ = set_dumpable_behavior(DumpableBehavior::NotDumpable);
        // The one peer answered is the library's user, looked up by name, never assumed.
        match serve(&mut Stdin::default(), ruya_users::uid_of(PEER_USER)) {
            Ok(served) => {
                eprintln!("ruya-artvet: {}", describe(&served));
                0
            }
            Err(err) => {
                eprintln!("ruya-artvet: the connection failed ({:?})", err.kind());
                1
            }
        }
    }
}
