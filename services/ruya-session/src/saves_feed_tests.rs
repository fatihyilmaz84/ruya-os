//! A run carried out with the test binary itself in the place of `systemd-run` and `systemctl`, and the calls to Saves1
//! over a connected pair to the interface `ruya-saves` serves.

use std::io::{Read, Write};

use futures_lite::future::{block_on, or, zip};
use ruya_saves::dbus::{SavesIface, OBJECT_PATH};
use ruya_saves::service::Saves;
use zbus::connection::{socket::Channel, Builder};

use super::*;

const CHILD: &str = "saves-child=";

/// The children, by the last argument: libtest takes it for one more filter that names no test.
#[test]
fn child_entry() {
    let Some(what) = std::env::args().find_map(|a| a.strip_prefix(CHILD).map(str::to_owned)) else {
        return;
    };
    let (what, dir) = what.split_once('@').expect("a folder");
    let dir = Path::new(dir);
    let say = |bytes: &[u8]| {
        let mut out = std::io::stdout().lock();
        let _ = out.write_all(bytes).and_then(|()| out.flush());
    };
    match what {
        // The agent: answers what it was asked.
        "agent" => {
            let mut asked = Vec::new();
            std::io::stdin().read_to_end(&mut asked).expect("stdin");
            say(&[b"answer:", &asked[..], &[0xff]].concat());
        }
        "endless" => loop {
            say(&[b'x'; 4096]);
            if !dir.exists() {
                break;
            }
            // Its reader went: the real one gets a SIGPIPE's error.
            if std::io::stdout().write_all(b"y").is_err() {
                std::process::exit(1);
            }
        },
        // systemd-run: the unit is there a moment later, and works until it is stopped.
        "unit" => {
            std::fs::write(dir.join("client"), "").expect("client");
            std::thread::sleep(Duration::from_millis(300));
            std::fs::write(dir.join("unit"), "").expect("unit");
            say(b"half an answer");
            let began = Instant::now();
            while !dir.join("stopped").exists() && began.elapsed() < Duration::from_secs(20) {
                std::thread::sleep(Duration::from_millis(10));
            }
        }
        // systemctl stop: only a unit that is there can be stopped.
        "stop" => {
            let ended = if dir.join("unit").exists() {
                "stopped"
            } else {
                "too-early"
            };
            std::fs::write(dir.join(ended), "").expect("stop");
        }
        code => std::process::exit(code.parse().expect("an exit code")),
    }
    std::process::exit(0);
}

fn child(what: &str, dir: &Path) -> Vec<String> {
    let me = std::env::current_exe().expect("this test");
    let entry = "saves_feed::tests::child_entry";
    let mode = format!("{CHILD}{what}@{}", dir.display());
    let me = me.to_string_lossy();
    [&me, "--exact", entry, "--nocapture", &mode]
        .map(str::to_owned)
        .to_vec()
}

fn commands(what: &str, state: &str, dir: &Path) -> Commands {
    let echo: &[&str] = if cfg!(windows) {
        &["cmd", "/C", "echo"]
    } else {
        &["echo"]
    };
    let state = [echo, &[state]].concat();
    Commands {
        run: child(what, dir),
        stop: child("stop", dir),
        state: state.into_iter().map(str::to_owned).collect(),
    }
}

fn bounds() -> Bounds {
    Bounds {
        time: Duration::from_secs(60),
        last: Duration::from_secs(90),
        ..Bounds::of(RunKind::Version)
    }
}

/// The run `what`, never cancelled.
fn carried(what: &str, state: &str, bounds: &Bounds) -> (Ended, Vec<u8>) {
    let dir = tempfile::tempdir().expect("a folder");
    run_agent(
        &commands(what, state, dir.path()),
        b"asked",
        bounds,
        &|| false,
    )
}

#[test]
fn every_end_of_a_run_has_its_word() {
    // The request goes in, the answer comes back byte for byte.
    let (ended, answer) = carried("agent", "inactive", &bounds());
    assert_eq!(ended, Ended::Done);
    assert!(answer.ends_with(b"answer:asked\xff"), "{answer:?}");
    // A folder of its sandbox is not there.
    assert_eq!(
        carried("226", "inactive", &bounds()),
        (Ended::NoData, vec![])
    );
    // systemd-run ends with 1 when the name is taken and when the agent failed: the unit that works tells.
    assert_eq!(carried("1", "active", &bounds()), (Ended::Busy, vec![]));
    assert_eq!(carried("1", "deactivating", &bounds()).0, Ended::Busy);
    assert_eq!(carried("1", "inactive", &bounds()), (Ended::Failed, vec![]));
}

#[test]
fn an_answer_over_its_size_is_no_answer() {
    let bounds = Bounds {
        answer: 100_000,
        ..bounds()
    };
    let ended = carried("endless", "inactive", &bounds);
    assert_eq!(ended, (Ended::Failed, vec![]));
}

#[test]
fn a_cancelled_run_ends_by_its_unit_also_when_that_was_not_there_yet() {
    let dir = tempfile::tempdir().expect("a folder");
    let commands = commands("unit", "inactive", dir.path());
    // Cancelled as soon as the client runs: the unit is still to come.
    let cancelled = || dir.path().join("client").exists();
    let ended = run_agent(&commands, b"asked", &bounds(), &cancelled);
    // The client ends with 0 then, as systemd-run does for a unit it was asked to stop: half an answer is none.
    assert_eq!(ended, (Ended::Cancelled, vec![]));
    assert!(dir.path().join("stopped").exists(), "the unit was stopped");

    // One that is cancelled before it began is not begun.
    let dir = tempfile::tempdir().expect("a folder");
    let commands = self::commands("unit", "inactive", dir.path());
    let ended = run_agent(&commands, b"asked", &bounds(), &|| true);
    assert_eq!(ended, (Ended::Cancelled, vec![]));
    assert!(!dir.path().join("client").exists());
}

#[test]
fn a_run_that_takes_too_long_is_stopped_by_its_unit() {
    let dir = tempfile::tempdir().expect("a folder");
    let commands = commands("unit", "inactive", dir.path());
    let bounds = Bounds {
        time: Duration::from_millis(600),
        ..bounds()
    };
    let ended = run_agent(&commands, b"asked", &bounds, &|| false);
    assert_eq!(ended, (Ended::Failed, vec![]));
    assert!(dir.path().join("stopped").exists(), "the unit was stopped");
}

/// ruya-saves gives a run 30 s on top of its time before it counts it as lost.
#[test]
fn a_run_is_over_before_its_service_gives_it_up() {
    for kind in [RunKind::List, RunKind::Version, RunKind::Store] {
        let bounds = Bounds::of(kind);
        assert!(kind.time() < bounds.time && bounds.time < bounds.last);
        assert!(bounds.last < kind.time() + Duration::from_secs(30));
    }
}

/// The arguments and replies of every call are those of the interface ruya-saves serves.
#[test]
fn the_calls_are_the_ones_saves1_takes() {
    let late = async {
        async_io::Timer::after(Duration::from_secs(60)).await;
        panic!("it waits for ever");
    };
    let test = async {
        let (here, there) = Channel::pair();
        let guid = zbus::Guid::generate();
        let end = |socket| {
            let end = Builder::authenticated_socket(socket, guid.clone());
            end.expect("a socket").p2p()
        };
        let iface = SavesIface::new(Saves::new("0".repeat(32)), true);
        let service = end(here).serve_at(OBJECT_PATH, iface).expect("served");
        let (_service, client) = zip(service.build(), end(there).build()).await;
        let client = client.expect("connected");
        let mut signals = MessageStream::from(&client);
        let bus = Bus(client);
        let to = SAVES_NAME;
        // Without a bus nobody has an address, which a sign-in must know.
        let signed_in = bus.sign_in("p1", vec![], vec![]).await;
        assert_eq!(signed_in, Err("a reply of nobody".to_owned()));
        let run = loop {
            let message = signals.next().await.expect("open").expect("a message");
            let header = message.header();
            if header.member().is_some_and(|m| m.as_str() == "RunWanted") {
                break message.body().deserialize::<String>().expect("a run");
            }
        };
        let taken = bus.take_run(to, &run).await.expect("taken");
        let want = ["ok", "p1", "", "list", r#"{"verb":"list","skip":[]}"#];
        let got = [
            &taken.status,
            &taken.profile,
            &taken.app,
            &taken.kind,
            &taken.request,
        ];
        assert_eq!(got, want);
        let app = "org.example.A";
        assert_eq!(bus.app_started(to, "p1", app).await, Ok("ok".to_owned()));
        assert_eq!(
            bus.app_ended(to, "p1", app, true).await,
            Ok("ok".to_owned())
        );
        let put = bus.put_result(to, &run, Ended::Done, vec![0xff]).await;
        assert_eq!(put, Ok("ok".to_owned()));
        let put = bus.put_result(to, &run, Ended::Failed, vec![]).await;
        assert_eq!(put, Ok("not-found".to_owned()));
    };
    block_on(or(test, late));
}
