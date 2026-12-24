//! Saves1 over a connected pair, without a bus: who may call, a run from its signal to its result, what is dropped, and
//! the end of the process.

use std::collections::HashMap;
use std::future::Future;
use std::sync::Arc;
use std::time::Duration;

use futures_lite::future::{block_on, or, zip};
use futures_lite::StreamExt;
use ruya_flatpak::maker::InstalledRow;
use ruya_saves::dbus::{SavesIface, Shared, OBJECT_PATH};
use ruya_saves::service::Saves;
use zbus::connection::{socket::Channel, Builder};
use zbus::message::Type;
use zbus::zvariant::{DynamicType, OwnedValue};
use zbus::{Connection, MessageStream};

type Dict = HashMap<String, OwnedValue>;
type Games = (String, u32, Vec<Dict>, Vec<Dict>, Dict);

const APP: &str = "org.example.Game";
const COMMIT: &str = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";
const MAKER: &str = "remote:flathub";

struct Pair {
    client: Connection,
    signals: MessageStream,
    service: Connection,
    shared: Arc<Shared>,
}

/// The clock's word: a stand-in for the properties of timedate1.
struct Clock(bool);

#[zbus::interface(name = "org.freedesktop.timedate1")]
impl Clock {
    #[zbus(property, name = "NTPSynchronized")]
    fn synchronized(&self) -> bool {
        self.0
    }
}

struct Library;

#[zbus::interface(name = "org.ruyaos.Library1")]
impl Library {
    #[zbus(out_args("status", "apps"))]
    fn installed_apps(&self) -> (String, Vec<InstalledRow>) {
        let row = [APP, "user", COMMIT, MAKER].map(str::to_owned);
        ("ok".to_owned(), vec![row.into()])
    }
}

/// A test that waits for ever fails instead.
fn run<T>(test: impl Future<Output = T>) -> T {
    let late = async {
        async_io::Timer::after(Duration::from_secs(60)).await;
        panic!("it waits for ever");
    };
    block_on(or(test, late))
}

async fn pair(everyone: bool) -> Pair {
    pair_at(everyone, Clock(true)).await
}

async fn pair_at(everyone: bool, clock: Clock) -> Pair {
    let (here, there) = Channel::pair();
    let guid = zbus::Guid::generate();
    let iface = SavesIface::new(Saves::new("0123456789abcdef".repeat(2)), everyone);
    let shared = iface.shared();
    let end = |socket| {
        Builder::authenticated_socket(socket, guid.clone())
            .unwrap()
            .p2p()
    };
    let service = end(here).serve_at(OBJECT_PATH, iface).unwrap().build();
    // The peer is the rest of the system too: what the service asks others is answered here.
    let system = end(there)
        .serve_at("/org/freedesktop/timedate1", clock)
        .unwrap();
    let system = system.serve_at("/org/ruyaos/Library1", Library).unwrap();
    let (service, client) = zip(service, system.build()).await;
    let client = client.unwrap();
    Pair {
        signals: MessageStream::from(&client),
        client,
        service: service.unwrap(),
        shared,
    }
}

impl Pair {
    async fn call<T>(&self, member: &str, body: &(impl serde::Serialize + DynamicType)) -> T
    where
        T: serde::de::DeserializeOwned + zbus::zvariant::Type,
    {
        let iface = Some("org.ruyaos.Saves1");
        let call = self
            .client
            .call_method(None::<&str>, OBJECT_PATH, iface, member, body);
        let reply = call.await.unwrap_or_else(|e| panic!("{member}: {e}"));
        reply.body().deserialize().unwrap()
    }

    /// The next signal `member`.
    async fn heard(&mut self, member: &str) -> zbus::Message {
        loop {
            let message = self.signals.next().await.expect("open").expect("a message");
            let header = message.header();
            let is = header.member().is_some_and(|m| m.as_str() == member);
            if is && message.message_type() == Type::Signal {
                return message;
            }
        }
    }

    async fn sign_in(&self, profile: &str) -> String {
        let none: Vec<String> = Vec::new();
        self.call("SignedIn", &(profile, &none, &none)).await
    }

    /// Takes the run that is wanted next: its id, kind and request.
    async fn take(&mut self) -> (String, String, String) {
        let run: String = self.heard("RunWanted").await.body().deserialize().unwrap();
        let taken: (String, String, String, String, String) = self.call("TakeRun", &(&run,)).await;
        assert_eq!((taken.0.as_str(), taken.1.as_str()), ("ok", "p1"));
        (run, taken.3, taken.4)
    }

    async fn put(&self, run: &str, outcome: &str, data: &[u8]) -> String {
        self.call("PutResult", &(run, outcome, data)).await
    }

    async fn games(&self) -> Games {
        self.call("ListGames", &("p1", 0u32, 40u32)).await
    }
}

/// The lines the agent prints for a profile with one app: a game of 7 bytes, `changed`, and its versions.
fn listed(changed: bool, versions: &str) -> String {
    let left_out = LEFT_OUT;
    format!(
        r#"{{"app":"{APP}","journal":false,"games":[{{"game":"main","title":"Lanternfall","bytes":7,"changed_at":5,"changed":{changed},"too_large":false,"unreadable":false,"states_left_out":false,"slots":[{{"kind":"save","slot":"slot1","save":{{"title":"Harbour","saved_at":5,"size":7,"play_seconds":60,"auto":false}}}}]}}],"versions":[{versions}],"bytes":7,"stays":7,"full":false,"left_out":{left_out}}}
{{"end":true,"apps":1,"left_out":false,"limit":100}}
"#
    )
}

const LEFT_OUT: &str =
    r#"{"games":false,"slots":false,"files":false,"versions":false,"unreadable":false}"#;
const VERSION: &str = r#"{"version":"1-0123456789abcdef0123456789abcdef","game":"main","title":"Lanternfall","time":5,"reason":"found","kept":false,"all":false,"bytes":7,"states_left_out":false,"slots_left_out":0,"slots":[{"kind":"save","slot":"slot1","title":"Harbour","saved_at":5,"size":7,"play_seconds":60,"auto":false}]}"#;

/// The agent's line after it made that version.
fn made() -> String {
    format!(
        r#"{{"status":"ok","made":[{{"game":"main","status":"ok"}}],"cleared":[],"versions":[{VERSION}],"bytes":7,"stays":7,"full":false,"full_new":false,"left_out":{LEFT_OUT}}}"#
    )
}

fn text(record: &Dict, key: &str) -> String {
    <&str>::try_from(&*record[key]).expect(key).to_owned()
}

/// Without a bus nobody can say who called: only the methods that are not root's are answered.
#[test]
fn a_caller_that_is_not_root_is_refused() {
    run(async {
        let pair = pair(false).await;
        assert_eq!(pair.sign_in("p1").await, "not-allowed");
        for member in ["AppStarted", "Forget", "TakeRun"] {
            let status: Vec<String> = match member {
                "AppStarted" => vec![pair.call(member, &("p1", APP)).await],
                "Forget" => vec![pair.call(member, &(APP,)).await],
                _ => {
                    let taken: (String, String, String, String, String) =
                        pair.call(member, &("1-x",)).await;
                    vec![taken.0]
                }
            };
            assert_eq!(status, ["not-allowed"], "{member}");
        }
        let ended: String = pair.call("AppEnded", &("p1", APP, true)).await;
        assert_eq!(ended, "not-allowed");
        assert_eq!(pair.put("1-x", "failed", b"").await, "not-allowed");
        assert_eq!(pair.games().await.0, "no-profile");
    });
}

#[test]
fn a_sign_in_lists_and_keeps_what_changed() {
    run(async {
        let mut pair = pair(true).await;
        assert_eq!(pair.sign_in("p1").await, "ok");
        let before = pair.games().await;
        assert_eq!((before.0.as_str(), before.1), ("ok", 0));
        assert!(!bool::try_from(&*before.4["known"]).unwrap());
        let (run, kind, request) = pair.take().await;
        assert_eq!(
            (kind.as_str(), request.as_str()),
            ("list", r#"{"verb":"list","skip":[]}"#)
        );
        // Not a word of the contract, and data beside another word than "done": the run stays out.
        assert_eq!(pair.put(&run, "fine", b"").await, "invalid-argument");
        assert_eq!(pair.put(&run, "failed", b"x").await, "invalid-argument");
        assert_eq!(
            pair.put(&run, "done", listed(true, "").as_bytes()).await,
            "ok"
        );
        assert_eq!(pair.put(&run, "done", b"").await, "not-found");
        let (run, kind, request) = pair.take().await;
        assert_eq!(kind, "version");
        assert!(request.contains(r#""clock_trusted":true"#), "{request}");
        assert!(
            request.contains(COMMIT) && request.contains(MAKER),
            "{request}"
        );
        assert!(
            request.contains(r#""reason":"found","room":100"#),
            "{request}"
        );
        assert_eq!(pair.put(&run, "done", made().as_bytes()).await, "ok");
        let changed = pair.heard("GamesChanged").await;
        let (profile, _): (String, Vec<String>) = changed.body().deserialize().unwrap();
        assert_eq!(profile, "p1");
        let (status, total, games, apps, summary) = pair.games().await;
        assert_eq!(
            (status.as_str(), total, games.len(), apps.len()),
            ("ok", 1, 1, 1)
        );
        assert!(bool::try_from(&*summary["known"]).unwrap());
        let (id, title) = (text(&games[0], "id"), text(&games[0], "title"));
        assert_eq!(title, "Lanternfall");
        type Page = (String, u32, Vec<Dict>);
        let of_game = ("p1", id.as_str(), 0u32, 40u32);
        let slots: Page = pair.call("ListSlots", &of_game).await;
        assert_eq!(
            (slots.1, text(&slots.2[0], "title")),
            (1, "Harbour".to_owned())
        );
        let versions: Page = pair.call("ListVersions", &of_game).await;
        assert_eq!(
            (versions.1, text(&versions.2[0], "reason")),
            (1, "found".to_owned())
        );
        let none: Page = pair.call("ListDamaged", &("p1", APP, 0u32, 40u32)).await;
        assert_eq!((none.0.as_str(), none.1), ("ok", 0));
        // Every reader names the profile it means, and a page has a limit.
        let of_other: Page = pair.call("ListSlots", &("p2", &id, 0u32, 40u32)).await;
        assert_eq!((of_other.0.as_str(), of_other.2.len()), ("no-profile", 0));
        let too_many: Page = pair.call("ListVersions", &("p1", &id, 0u32, 501u32)).await;
        assert_eq!(too_many.0, "invalid-argument");
        let past: Page = pair.call("ListSlots", &("p1", &id, 5u32, 40u32)).await;
        assert_eq!((past.0.as_str(), past.1, past.2.len()), ("ok", 1, 0));
        let kept: (String, String) = pair.call("Keep", &("p1", &id)).await;
        assert_eq!(kept, ("ok".to_owned(), "job-1".to_owned()));
        let (profile, job): (String, Dict) =
            pair.heard("JobChanged").await.body().deserialize().unwrap();
        assert_eq!(
            (profile.as_str(), text(&job, "state")),
            ("p1", "queued".to_owned())
        );
    });
}

/// What code of the profile's user printed instead of the agent: nothing of it is taken in, and the run counts
/// as lost, so the next one lists. (One over the limit is ruya-saves-format's test: 32 MiB take a debug build a minute here.)
#[test]
fn a_hostile_answer_is_dropped_whole() {
    let good = listed(true, "");
    let path = good.replace(r#""game":"main""#, r#""game":"../../etc""#);
    let hidden = good.replace("Harbour", "Har\\u202ebour");
    let cut = good[..good.len() - 30].to_owned();
    for hostile in [path, hidden, cut, made()] {
        assert_ne!(hostile, good);
        run(async {
            let mut pair = pair(true).await;
            assert_eq!(pair.sign_in("p1").await, "ok");
            let (run, ..) = pair.take().await;
            assert_eq!(pair.put(&run, "done", hostile.as_bytes()).await, "ok");
            let games = pair.games().await;
            assert_eq!((games.1, games.3.len()), (0, 0));
            assert!(!bool::try_from(&*games.4["known"]).unwrap());
            let (run, kind, _) = pair.take().await;
            assert_eq!(kind, "list", "once more");
            assert_eq!(pair.put(&run, "done", good.as_bytes()).await, "ok");
            assert_eq!(pair.games().await.1, 1);
        });
    }
}

#[test]
fn forget_waits_until_the_run_of_the_app_ended() {
    run(async {
        let mut pair = pair(true).await;
        assert_eq!(pair.sign_in("p1").await, "ok");
        let (list, ..) = pair.take().await;
        assert_eq!(
            pair.put(&list, "done", listed(true, "").as_bytes()).await,
            "ok"
        );
        let (run, ..) = pair.take().await;
        let client = pair.client.clone();
        let forget = async {
            let iface = Some("org.ruyaos.Saves1");
            let call = client.call_method(None::<&str>, OBJECT_PATH, iface, "Forget", &(APP,));
            call.await.unwrap().body().deserialize::<String>().unwrap()
        };
        let session = async {
            let unwanted = pair.heard("RunUnwanted").await;
            assert_eq!(unwanted.body().deserialize::<String>().unwrap(), run);
            assert_eq!(pair.put(&run, "cancelled", b"").await, "ok");
        };
        let (answer, ()) = zip(forget, session).await;
        assert_eq!(answer, "ok");
        assert_eq!(pair.games().await.1, 0);
    });
}

/// The process ends with the profile, while its clock runs.
#[test]
fn the_process_ends_with_the_profile() {
    run(async {
        let pair = pair(true).await;
        assert_eq!(pair.sign_in("p1").await, "ok");
        let (shared, service) = (pair.shared.clone(), pair.service.clone());
        let leave = async {
            shared.wait_to_leave().await;
            true
        };
        let time = async {
            shared.keep_time(&service).await.unwrap();
            false
        };
        let switch = async {
            let again = pair.sign_in("p2").await;
            // What comes before the process is gone is not taken in either.
            let games = pair.games().await.0;
            (again, games, pair.sign_in("p2").await)
        };
        let (left, (again, games, still)) = zip(or(leave, time), switch).await;
        assert!(left);
        assert_eq!(
            (again.as_str(), games.as_str(), still.as_str()),
            ("again", "no-profile", "again")
        );
    });
}

/// Only systemd's yes makes the clock a right one.
#[test]
fn a_clock_that_is_not_synchronised_is_not_trusted() {
    run(async {
        let mut pair = pair_at(true, Clock(false)).await;
        assert_eq!(pair.sign_in("p1").await, "ok");
        let (list, ..) = pair.take().await;
        assert_eq!(
            pair.put(&list, "done", listed(true, "").as_bytes()).await,
            "ok"
        );
        let (_, kind, request) = pair.take().await;
        assert_eq!(kind, "version");
        assert!(request.contains(r#""clock_trusted":false"#), "{request}");
    });
}
