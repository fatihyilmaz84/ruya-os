//! What tells the service when to read the remotes again, and the loop that does. The network comes
//! by Devices1.Network's `Connected`, as for the ROM collection's box art (RUY-2196); whether the
//! console plays by Session1's `ListRunning`, asked again when an app ended or was frozen. Neither
//! service has to be there: ruya-devices starts after this one.

use std::collections::HashMap;
use std::future::Future;
use std::time::Duration;

use async_channel::{Receiver, Sender};
use futures_lite::future::{or, zip};
use futures_lite::StreamExt as _;
use zbus::zvariant::{OwnedValue, Value};
use zbus::{Connection, MatchRule, MessageStream};

use crate::reread::Rereads;

const DEVICES_NAME: &str = "org.ruyaos.Devices1";
const DEVICES_PATH: &str = "/org/ruyaos/Devices1";
const NETWORK_INTERFACE: &str = "org.ruyaos.Devices1.Network";
const CONNECTED: &str = "Connected";
const SESSION_NAME: &str = "org.ruyaos.Session1";
const SESSION_PATH: &str = "/org/ruyaos/Session1";
const FROZEN_CHANGED: &str = "FrozenChanged";
const APP_EXITED: &str = "AppExited";

/// How long Session1 may take to say what runs.
const ANSWER: Duration = Duration::from_secs(10);
/// A read that waits for the end of a game asks again after this long, should the signal be lost.
const ASK_AGAIN: Duration = Duration::from_secs(60 * 60);

/// Why the loop looks up before its time.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Wake {
    /// The console is connected.
    Connected,
    /// An app ended or was frozen (or thawed).
    Apps,
    /// The permissions of an app could not be read (`Store::with_on_unread`).
    Unread,
}

/// Sends a [`Wake`] for each of the signals. Runs as long as the connection does.
pub async fn follow(connection: &Connection, wakes: Sender<Wake>) {
    let session = |member| {
        MatchRule::builder()
            .msg_type(zbus::message::Type::Signal)
            .sender(SESSION_NAME)
            .and_then(|b| b.path(SESSION_PATH))
            .and_then(|b| b.interface(SESSION_NAME))
            .and_then(|b| b.member(member))
            .map(|b| b.build())
    };
    let connected = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(DEVICES_NAME)
        .and_then(|b| b.path(DEVICES_PATH))
        .and_then(|b| b.interface(NETWORK_INTERFACE))
        .and_then(|b| b.member(CONNECTED))
        .map(|b| b.build());
    let each = |rule: zbus::Result<MatchRule<'static>>, wake: Wake| {
        let wakes = wakes.clone();
        async move {
            let stream = match rule {
                Ok(rule) => MessageStream::for_match_rule(rule, connection, None).await,
                Err(err) => Err(err),
            };
            let mut stream = match stream {
                Ok(stream) => stream,
                // The read is then tried by its timer alone.
                Err(err) => return eprintln!("ruya-store: cannot follow {wake:?}: {err}"),
            };
            while let Some(message) = stream.next().await {
                if message.is_ok() {
                    let _ = wakes.send(wake).await;
                }
            }
        }
    };
    zip(
        each(connected, Wake::Connected),
        zip(
            each(session(FROZEN_CHANGED), Wake::Apps),
            each(session(APP_EXITED), Wake::Apps),
        ),
    )
    .await;
}

/// Whether the console plays now. A Session1 that does not answer runs nothing.
pub async fn playing(connection: &Connection) -> bool {
    let call = async {
        let to = Some(SESSION_NAME);
        let reply = connection
            .call_method(to, SESSION_PATH, to, "ListRunning", &())
            .await?;
        reply.body().deserialize::<Vec<_>>()
    };
    let answer = ruya_bus::call::ask_within(ANSWER, call).await;
    plays(&answer.unwrap_or_default())
}

/// Whether one of Session1's running records is an app that is not frozen. The Steam client is none:
/// it is never frozen (ADR-042), and its games have records of their own.
fn plays(running: &[HashMap<String, OwnedValue>]) -> bool {
    let is = |record: &HashMap<String, OwnedValue>, key: &str, value: Value<'_>| {
        record.get(key).is_some_and(|v| **v == value)
    };
    running.iter().any(|record| {
        let steam_client = is(record, "app_id", ruya_flatpak::STEAM_APP_ID.into())
            && is(record, "parent", "".into());
        !steam_client && !is(record, "frozen", true.into())
    })
}

/// Reads the remotes (`read`: whether all could be read) at the start, and again as [`Rereads`] says,
/// for as long as the service runs. A read that is due while the console plays (`playing`) waits for
/// the end of it; the first one does not, as nothing is known before it.
pub async fn keep_catalogue<R: Future<Output = bool>, P: Future<Output = bool>>(
    wakes: &Receiver<Wake>,
    now: impl Fn() -> i64,
    read: impl Fn() -> R,
    playing: impl Fn() -> P,
) {
    let mut rereads = Rereads::default();
    let mut started = false;
    loop {
        let wait = match rereads.wait(now()) {
            0 if started && playing().await => ASK_AGAIN,
            0 => {
                started = true;
                rereads.began(now());
                let good = read().await;
                rereads.ended(good);
                Duration::ZERO
            }
            secs => Duration::from_secs(secs.unsigned_abs()),
        };
        // What came meanwhile first, then whichever is first: a wake or the time.
        let mut woken = wakes.try_recv().ok();
        if woken.is_none() && !wait.is_zero() {
            let wake = async {
                match wakes.recv().await {
                    Ok(wake) => Some(wake),
                    Err(_) => std::future::pending().await,
                }
            };
            let late = async {
                async_io::Timer::after(wait).await;
                None
            };
            woken = or(wake, late).await;
        }
        match woken {
            Some(Wake::Connected) => rereads.connected(),
            Some(Wake::Unread) => rereads.unread(now()),
            Some(Wake::Apps) | None => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures_lite::future::{block_on, poll_once};
    use std::cell::{Cell, RefCell};

    fn record(app: &str, parent: &str, frozen: bool) -> HashMap<String, OwnedValue> {
        let own = |v: Value<'_>| OwnedValue::try_from(v).unwrap();
        HashMap::from([
            ("app_id".to_owned(), own(app.into())),
            ("parent".to_owned(), own(parent.into())),
            ("frozen".to_owned(), own(frozen.into())),
        ])
    }

    #[test]
    fn an_app_that_is_not_frozen_plays_and_the_steam_client_does_not() {
        let steam = ruya_flatpak::STEAM_APP_ID;
        assert!(!plays(&[]));
        assert!(!plays(&[record("org.a.Game", "", true)]));
        assert!(plays(&[
            record("org.a.Game", "", true),
            record("org.a.B", "", false)
        ]));
        assert!(!plays(&[record(steam, "", false)]));
        assert!(!plays(&[
            record(steam, "", false),
            record(steam, "unit", true)
        ]));
        assert!(plays(&[
            record(steam, "", false),
            record(steam, "unit", false)
        ]));
        assert!(plays(&[HashMap::new()]), "a record nobody can read");
    }

    /// The loop with a clock, a network and a game of the test's. `step` lets it do all it can now.
    struct Console {
        now: Cell<i64>,
        online: Cell<bool>,
        playing: Cell<bool>,
        reads: RefCell<Vec<i64>>,
        asked: Cell<u32>,
        wakes: (Sender<Wake>, Receiver<Wake>),
    }

    impl Console {
        fn new(online: bool) -> Self {
            Console {
                now: Cell::new(0),
                online: Cell::new(online),
                playing: Cell::new(false),
                reads: RefCell::default(),
                asked: Cell::new(0),
                wakes: async_channel::unbounded(),
            }
        }

        fn run(&self) -> impl Future<Output = ()> + '_ {
            let read = || async {
                self.reads.borrow_mut().push(self.now.get());
                self.online.get()
            };
            let playing = || async {
                self.asked.set(self.asked.get() + 1);
                self.playing.get()
            };
            keep_catalogue(&self.wakes.1, || self.now.get(), read, playing)
        }

        fn at(&self, now: i64, wake: Wake) {
            self.now.set(now);
            self.wakes.0.try_send(wake).unwrap();
        }
    }

    /// Runs the loop until it waits, then `$do`, and so on.
    macro_rules! steps {
        ($console:expr, $($do:expr;)*) => {{
            let mut run = Box::pin($console.run());
            assert!(block_on(poll_once(&mut run)).is_none());
            $($do; assert!(block_on(poll_once(&mut run)).is_none());)*
        }};
    }

    #[test]
    fn a_console_that_booted_before_its_network_reads_when_it_comes() {
        let c = Console::new(false);
        steps!(c,
            { c.online.set(true); c.at(4, Wake::Connected) };
            c.at(5, Wake::Connected);
            c.at(500, Wake::Connected);
        );
        assert_eq!(*c.reads.borrow(), [0, 4], "once: the read was good");
    }

    #[test]
    fn a_network_that_comes_and_goes_makes_no_storm() {
        let c = Console::new(false);
        let mut run = Box::pin(c.run());
        for now in 0..=600 {
            c.at(now, Wake::Connected);
            assert!(block_on(poll_once(&mut run)).is_none());
        }
        drop(run);
        let reads = c.reads.borrow();
        assert_eq!(reads[..3], [0, 0, 60]);
        assert_eq!(reads.len(), 12, "once a minute at most: {reads:?}");
    }

    #[test]
    fn a_read_waits_for_the_end_of_the_game() {
        let c = Console::new(false);
        steps!(c,
            { c.playing.set(true); c.online.set(true); c.at(4, Wake::Connected) };
            c.at(900, Wake::Connected);
            { c.playing.set(false); c.at(4000, Wake::Apps) };
        );
        assert_eq!(*c.reads.borrow(), [0, 4000]);
        assert_eq!(
            c.asked.get(),
            3,
            "asked when something happened, not between"
        );
    }

    #[test]
    fn permissions_nobody_could_read_bring_the_next_read_with_the_network() {
        let c = Console::new(true);
        steps!(c,
            c.at(900, Wake::Unread);
            c.at(905, Wake::Connected);
            c.at(990, Wake::Connected);
        );
        assert_eq!(*c.reads.borrow(), [0, 905]);
    }

    #[test]
    fn a_console_that_stays_on_reads_once_a_day() {
        let c = Console::new(true);
        let day = crate::reread::DAY;
        steps!(c,
            c.at(day - 1, Wake::Apps);
            c.at(day, Wake::Apps);
        );
        assert_eq!(*c.reads.borrow(), [0, day]);
    }
}
