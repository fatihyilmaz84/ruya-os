//! ruya-inputd: the Ruya Input service (06-input.md). On Linux it reads every gamepad, makes the
//! navigation keys and the profile's virtual pads, and serves org.ruyaos.Input1 on the system
//! bus as the system user `ruya-input`. With `--session` (development, any OS) it serves the
//! contract on the session bus with no devices and the profiles p1..p3; controller profiles are
//! kept under `$STATE_DIRECTORY/profiles` (default: `ruya-inputd-session` in the temp directory).

use std::sync::Arc;

use futures_lite::future::block_on;
use ruya_bus::args::session_or_end;
use ruya_inputd::accounts::FixedAccounts;
use ruya_inputd::book::{Book, DirStore};
use ruya_inputd::dbus::{instance, serve, DynBackend, Shared};
use ruya_inputd::owners::Owners;
use ruya_inputd::routing::{NullBackend, Router};

const USAGE: &str = "usage: ruya-inputd [--session]\n\
     Serves org.ruyaos.Input1 on the system bus; --session: on the session bus, for development.";

fn main() {
    let session = session_or_end(USAGE);
    if !session {
        #[cfg(target_os = "linux")]
        {
            if let Err(err) = ruya_inputd::linux::run() {
                eprintln!("ruya-inputd: fatal: {err}");
                std::process::exit(1);
            }
            return;
        }
        #[cfg(not(target_os = "linux"))]
        {
            eprintln!("ruya-inputd only runs on Linux (or with --session)");
            std::process::exit(1);
        }
    }
    let fatal = |err: ruya_bus::Error| -> ! {
        eprintln!("ruya-inputd: fatal: {err}");
        std::process::exit(1)
    };
    let instance = block_on(instance(true)).unwrap_or_else(|err| fatal(err));
    let accounts = FixedAccounts(vec![
        ("p1".into(), 1001),
        ("p2".into(), 1002),
        ("p3".into(), 1003),
    ]);
    let backend: DynBackend = Box::new(NullBackend);
    let mut router = Router::new(backend, Box::new(accounts));
    let state = std::env::var_os("STATE_DIRECTORY")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| std::env::temp_dir().join("ruya-inputd-session"));
    router.set_book(Book::new(Arc::new(DirStore::new(state.join("profiles")))));
    router.set_owners(Owners::load(state.clone()));
    let (shared, notices) = Shared::new(router);
    fatal(block_on(serve(&instance, shared, notices)))
}
