//! The apps' lifecycle, told to Platform1 (RUY-1099, ADR-022): the sender of the core's
//! `LifecycleNotice`s (`Session::with_lifecycle`) to `org.ruyaos.Platform1.Manage.NotifyLifecycle`,
//! one call per own scope of the instance (`Session::scope_lister`), since Platform1 knows an app
//! instance by its Flatpak scope.
//!
//! The notices are sent in the order the core made them, on a thread of their own (`run`), so a
//! slow listing or a slow Platform1 holds up neither a `Session1` call nor the event loop:
//! `Background` and `Resume` are answered at once and get `NOTIFY_SLACK`. A `Stopping` is waited
//! for on a thread of its own, and its whole wait (the scope listing, then all scopes asked at
//! once) ends by its deadline counted from the notice (`save_wait`); then the core sends the
//! SIGTERM (`Session::saved`). Platform1 missing, failing or late counts as nothing registered
//! (`not-registered`), logged once per start of this service. Every call is best effort: nothing
//! here can keep a freeze, a thaw or a stop from happening, and a stop waits at most its deadline.
//! When a run has ended, `Ended` goes to each scope it had (RUY-1154), which come with the notice
//! (`LifecycleNotice::scopes`) because a scope that has gone cannot be listed.
//!
//! The launch record (ADR-048 A15.4, RUY-1455) goes the same ordered way, so it is ahead of the
//! run's `Ended`: when a run this service started is identified (`LifecycleEvent::Launched`), one
//! `Manage.GrantLaunch(profile, app, scope, rom)` (`platform_grant`, `grant_launch`) for its
//! instance scope, with the ROM of a `rom:<id>` launch ("" for any other). A record with a ROM
//! that is not "ok" (any other status, a failed call, no answer in time) stops the run
//! (`Session::launch_refused`: it ends `launch-failed`); one without a ROM is logged and the run
//! goes on (amendment (j): Platform1 down never blocks a launch without a ROM).
//!
//! The record survives a restart of either service (ADR-048 A15 amendment k, RUY-1640):
//! `watch_platform` follows Platform1's owner, and on a new one the core queues one re-grant per
//! run whose record is open (`Session::platform_owner_changed`), behind what is queued already, so
//! a launch that ends later gets its `EndLaunch` after its re-grant; a run adopted after this
//! service's restart sends its grant as a re-grant at its `Identified`. A re-grant
//! (`LifecycleNotice::regrant`) that is not "ok" is only logged, with or without a ROM.
//!
//! The record's end goes the same way (ADR-048 A15 amendment e, RUY-1630): at the first of the
//! run's unit ending and its scope ending (`LifecycleEvent::LaunchEnded`), one
//! `Manage.EndLaunch(profile, scope)` (`platform_end`, `end_launch`), ahead of the run's `Ended`.
//! It is bounded by the slack like the grant, so a Platform1 that is down costs at most that
//! much ahead of the notices behind it; an answer other than "ok" is only logged.

use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::task::Poll;
use std::time::{Duration, Instant};

use async_channel::Receiver;
use zbus::{Connection, MessageStream};

use crate::dbus::{lock, owner_rule, Shared};
use crate::runner_choice::ask_within;
use crate::session::{LifecycleEvent, LifecycleNotice};
use crate::spawner::ScopeLister;

pub const PLATFORM_NAME: &str = "org.ruyaos.Platform1";
pub const PLATFORM_PATH: &str = "/org/ruyaos/Platform1";
pub const MANAGE_INTERFACE: &str = "org.ruyaos.Platform1.Manage";

/// How long a `NotifyLifecycle` of a `Background` or a `Resume` (answered at once) may take. A
/// `Stopping` has what is left of its deadline instead (round 2, lead: never beyond it).
pub const NOTIFY_SLACK: Duration = Duration::from_secs(2);

/// The answer of one `NotifyLifecycle`.
pub type Reply = Pin<Box<dyn Future<Output = zbus::Result<String>> + Send>>;
/// `NotifyLifecycle(profile_id, scope, event, value_ms)`: Platform1 (`platform_notify`) or a fake.
pub type Notify = Arc<dyn Fn(String, String, &'static str, u64) -> Reply + Send + Sync>;

/// One call of `member` of Platform1's `Manage` over `connection` with the arguments `body`:
/// its status. The one way this service calls Platform1 (root-only members; this service is root).
fn manage_call<B>(connection: Connection, member: &'static str, body: B) -> Reply
where
    B: zbus::export::serde::Serialize + zbus::zvariant::DynamicType + Send + Sync + 'static,
{
    Box::pin(async move {
        connection
            .call_method(
                Some(PLATFORM_NAME),
                PLATFORM_PATH,
                Some(MANAGE_INTERFACE),
                member,
                &body,
            )
            .await?
            .body()
            .deserialize::<String>()
    })
}

/// `Manage.NotifyLifecycle` over `connection` (root-only in Platform1; this service is root).
pub fn platform_notify(connection: Connection) -> Notify {
    Arc::new(move |profile, scope, event, value_ms| {
        manage_call(
            connection.clone(),
            "NotifyLifecycle",
            (profile, scope, event, value_ms),
        )
    })
}

/// `GrantLaunch(profile_id, app_id, scope, rom_id)`: Platform1 (`platform_grant`) or a fake.
pub type Grant = Arc<dyn Fn(String, String, String, String) -> Reply + Send + Sync>;

/// `Manage.GrantLaunch` over `connection` (root-only in Platform1, ADR-048 A10.8; this service is
/// root): the launch record of an identified instance scope, with its ROM.
pub fn platform_grant(connection: Connection) -> Grant {
    Arc::new(move |profile, app_id, scope, rom_id| {
        manage_call(
            connection.clone(),
            "GrantLaunch",
            (profile, app_id, scope, rom_id),
        )
    })
}

/// One `GrantLaunch` of the launch record of `scope` (`app_id` of `profile`, the ROM entry
/// `rom_id` or ""), for at most `limit` (ADR-048 A15.4): `Ok` only when Platform1 answered "ok";
/// its other status, a failed call or no answer in time is the sentence for the journal.
pub async fn grant_launch(
    grant: &Grant,
    limit: Duration,
    profile: &str,
    app_id: &str,
    scope: &str,
    rom_id: &str,
) -> Result<(), String> {
    let call = grant(
        profile.to_owned(),
        app_id.to_owned(),
        scope.to_owned(),
        rom_id.to_owned(),
    );
    match ask_within(limit, call).await {
        Ok(status) if status == "ok" => Ok(()),
        Ok(status) => Err(format!("Platform1 answered \"{status}\"")),
        Err(why) => Err(why),
    }
}

/// `EndLaunch(profile_id, scope)`: Platform1 (`platform_end`) or a fake.
pub type End = Arc<dyn Fn(String, String) -> Reply + Send + Sync>;

/// `Manage.EndLaunch` over `connection` (root-only in Platform1; this service is root): the
/// launch of an instance scope has ended (ADR-048 A15 amendment e).
pub fn platform_end(connection: Connection) -> End {
    Arc::new(move |profile, scope| manage_call(connection.clone(), "EndLaunch", (profile, scope)))
}

/// One `EndLaunch` of the launch of `scope` in `profile`, for at most `limit`: `Ok` only when
/// Platform1 answered "ok"; its other status, a failed call or no answer in time is the sentence
/// for the journal.
pub async fn end_launch(
    end: &End,
    limit: Duration,
    profile: &str,
    scope: &str,
) -> Result<(), String> {
    match ask_within(limit, end(profile.to_owned(), scope.to_owned())).await {
        Ok(status) if status == "ok" => Ok(()),
        Ok(status) => Err(format!("Platform1 answered \"{status}\"")),
        Err(why) => Err(why),
    }
}

/// The way to Platform1: the calls, their slack, and whether a failure was logged yet.
#[derive(Clone)]
pub struct Link {
    notify: Notify,
    grant: Grant,
    end: End,
    slack: Duration,
    warned: Arc<AtomicBool>,
}

impl Link {
    pub fn new(notify: Notify, grant: Grant, end: End, slack: Duration) -> Self {
        Link {
            notify,
            grant,
            end,
            slack,
            warned: Arc::new(AtomicBool::new(false)),
        }
    }

    /// The end of the launch of `notice` (a `LaunchEnded`): `EndLaunch` for its scope. Nothing
    /// waits on it but the notices behind it; an answer other than "ok" is logged.
    async fn record_end(&self, notice: &LifecycleNotice) {
        for scope in &notice.scopes {
            if let Err(why) = end_launch(&self.end, self.slack, &notice.profile, scope).await {
                eprintln!("ruya-session: the launch end of {scope} was not taken ({why})");
            }
        }
    }

    /// The launch record of `notice` (a `Launched`): `GrantLaunch` for its scope. A first grant
    /// with a ROM that is not "ok" stops the run (`Session::launch_refused`); one without is
    /// logged. A re-grant that is not "ok" is logged and the run goes on, with or without a ROM
    /// (ADR-048 A15 amendment k.3).
    async fn record(&self, session: &Shared, notice: &LifecycleNotice) {
        for scope in &notice.scopes {
            let granted = grant_launch(
                &self.grant,
                self.slack,
                &notice.profile,
                &notice.app_id,
                scope,
                &notice.rom,
            )
            .await;
            let Err(why) = granted else {
                continue;
            };
            if notice.regrant {
                eprintln!(
                    "ruya-session: the launch record of {scope} was not taken again ({why}): it runs on"
                );
            } else if notice.rom.is_empty() {
                eprintln!("ruya-session: no launch record of {scope} ({why}): it runs without one");
            } else {
                eprintln!(
                    "ruya-session: no launch record of {scope} with rom:{} ({why}): stopped",
                    notice.rom
                );
                lock(session).launch_refused(&notice.instance);
            }
        }
    }

    /// One `NotifyLifecycle` for `scope` of `profile`, for at most `limit`: Platform1's status, or
    /// `not-registered` when it did not answer in time or the call failed (no Platform1 on the
    /// bus, its policy refused it), logged once per start of this service.
    async fn tell(
        &self,
        profile: &str,
        scope: &str,
        event: LifecycleEvent,
        limit: Duration,
    ) -> String {
        let Some((name, value_ms)) = event.as_call() else {
            return "not-registered".to_owned();
        };
        let call = (self.notify)(profile.to_owned(), scope.to_owned(), name, value_ms);
        match ask_within(limit, call).await {
            Ok(status) => status,
            Err(why) => {
                if !self.warned.swap(true, Ordering::Relaxed) {
                    eprintln!(
                        "ruya-session: Platform1 NotifyLifecycle failed ({why}): no app is told its lifecycle while it fails, a stop does not wait"
                    );
                }
                "not-registered".to_owned()
            }
        }
    }
}

/// Sends every notice from `notices`, in order, until the core drops its outbox. Blocks in the
/// scope listing: run it on its own thread (`run`).
pub async fn send_notices(session: Shared, notices: Receiver<LifecycleNotice>, link: Link) {
    while let Ok(notice) = notices.recv().await {
        if notice.event == LifecycleEvent::Launched {
            link.record(&session, &notice).await;
            continue;
        }
        if notice.event == LifecycleEvent::LaunchEnded {
            link.record_end(&notice).await;
            continue;
        }
        if notice.event == LifecycleEvent::Ended {
            // The run's scopes have gone, so they come with the notice; "ok" whatever they held.
            for scope in &notice.scopes {
                let status = link
                    .tell(&notice.profile, scope, notice.event, link.slack)
                    .await;
                if status != "ok" && status != "not-registered" {
                    eprintln!("ruya-session: Platform1 answered {status} to ended of {scope}");
                }
            }
            continue;
        }
        let lister = lock(&session).scope_lister(&notice.instance);
        if let LifecycleEvent::Stopping { .. } = notice.event {
            // Waited for apart, so the next notices (another app's Resume) do not wait for it.
            let (waiting, link) = (session.clone(), link.clone());
            let instance = notice.instance.clone();
            let spawned = std::thread::Builder::new()
                .name("save-wait".to_owned())
                .spawn(move || {
                    futures_lite::future::block_on(save_wait(&waiting, &link, &notice, lister))
                });
            if let Err(err) = spawned {
                eprintln!("ruya-session: cannot wait for {instance} to save: {err}");
                lock(&session).saved(&instance, Instant::now);
            }
            continue;
        }
        for scope in lister() {
            let status = link
                .tell(&notice.profile, &scope, notice.event, link.slack)
                .await;
            if status != "ok" && status != "not-registered" {
                eprintln!(
                    "ruya-session: Platform1 answered {status} to {:?} of {scope}",
                    notice.event
                );
            }
        }
    }
}

/// The save wait of `notice` (a `Stopping`), all of it within its deadline from `notice.at`: the
/// instance's scopes are listed (`lister`, on a thread of its own: a listing past the deadline
/// counts as none), each is told `Stopping` with what is left of the deadline and asked for at
/// most that long, all at once; then the stop (`Session::saved`).
async fn save_wait(session: &Shared, link: &Link, notice: &LifecycleNotice, lister: ScopeLister) {
    let LifecycleEvent::Stopping { deadline_ms } = notice.event else {
        return;
    };
    let end = notice.at + Duration::from_millis(deadline_ms);
    let started = Instant::now();
    let scopes = list_by(lister, end).await.unwrap_or_else(|| {
        eprintln!(
            "ruya-session: the scopes of {} were not listed in time: it is stopped without a Stopping",
            notice.instance
        );
        Vec::new()
    });
    let left = end.saturating_duration_since(Instant::now());
    let event = LifecycleEvent::Stopping {
        deadline_ms: u64::try_from(left.as_millis()).unwrap_or(u64::MAX),
    };
    let answers = join_all(
        scopes
            .iter()
            .map(|scope| link.tell(&notice.profile, scope, event, left))
            .collect(),
    )
    .await;
    if !answers.iter().all(|a| a == "not-registered") {
        eprintln!(
            "ruya-session: {} answered Stopping with {} in {} ms",
            notice.instance,
            answers.join(","),
            started.elapsed().as_millis()
        );
    }
    lock(session).saved(&notice.instance, Instant::now);
}

/// `lister`'s scopes, listed on a thread of its own; `None` when they are not there by `end` (or
/// the thread cannot start).
async fn list_by(lister: ScopeLister, end: Instant) -> Option<Vec<String>> {
    let (tx, rx) = async_channel::bounded(1);
    std::thread::Builder::new()
        .name("scope-list".to_owned())
        .spawn(move || {
            let _ = tx.send_blocking(lister());
        })
        .ok()?;
    futures_lite::future::or(async { rx.recv().await.ok() }, async {
        async_io::Timer::at(end).await;
        None
    })
    .await
}

/// Every future of `futures` to its end, side by side; the outputs in their order.
async fn join_all<F: Future>(futures: Vec<F>) -> Vec<F::Output> {
    let mut futures: Vec<Pin<Box<F>>> = futures.into_iter().map(Box::pin).collect();
    let mut outputs: Vec<Option<F::Output>> = futures.iter().map(|_| None).collect();
    futures_lite::future::poll_fn(|cx| {
        let mut pending = false;
        for (future, output) in futures.iter_mut().zip(outputs.iter_mut()) {
            if output.is_none() {
                match future.as_mut().poll(cx) {
                    Poll::Ready(value) => *output = Some(value),
                    Poll::Pending => pending = true,
                }
            }
        }
        if pending {
            Poll::Pending
        } else {
            Poll::Ready(())
        }
    })
    .await;
    outputs.into_iter().flatten().collect()
}

/// Follows Platform1's owner (`NameOwnerChanged`) for as long as the bus lasts: each new owner
/// (a start or restart of ruya-platform) holds no launch record, so the core queues the open
/// ones again (`Session::platform_owner_changed`, ADR-048 A15 amendment k.1). An owner that left
/// ("") changes nothing.
pub async fn watch_platform(connection: Connection, session: Shared) {
    let stream = match owner_rule(PLATFORM_NAME) {
        Ok(rule) => MessageStream::for_match_rule(rule, &connection, None).await,
        Err(err) => Err(err),
    };
    let mut owners = match stream {
        Ok(stream) => stream,
        Err(err) => return eprintln!("ruya-session: cannot follow Platform1's owner: {err}"),
    };
    while let Some(msg) = futures_lite::StreamExt::next(&mut owners).await {
        let new = msg.ok().and_then(|m| {
            let (_, _, new): (String, String, String) = m.body().deserialize().ok()?;
            Some(new)
        });
        if new.is_some_and(|owner| !owner.is_empty()) {
            let sent = lock(&session).platform_owner_changed();
            eprintln!(
                "ruya-session: Platform1 has a new owner: {sent} launch record(s) sent again"
            );
        }
    }
    eprintln!("ruya-session: the bus closed, Platform1's owner is not followed");
}

/// Starts `send_notices` on a thread of its own. When it cannot start, the outbox closes with
/// the receiver, and the core tells nothing and stops at once.
pub fn run(session: Shared, notices: Receiver<LifecycleNotice>, link: Link) {
    if let Err(err) = std::thread::Builder::new()
        .name("lifecycle".to_owned())
        .spawn(move || futures_lite::future::block_on(send_notices(session, notices, link)))
    {
        eprintln!("ruya-session: cannot tell Platform1 the apps' lifecycle: {err}");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dbus::DynSpawner;
    use crate::directory::ProfileSnapshot;
    use crate::rom_play::PlayChoice;
    use crate::session::{LaunchItem, LifecycleNotice, Session, Status, SAVE_WAIT};
    use crate::spawner::{unit_name, FakeSpawner, UnitEvent};
    use std::sync::Mutex;

    const APP: &str = "org.ruyaos.Racer";
    const SCOPE_A: &str = "app-flatpak-org.ruyaos.Racer-11.scope";
    const SCOPE_B: &str = "app-flatpak-org.ruyaos.Racer-12.scope";

    /// One `NotifyLifecycle` the fake got: profile, scope, event, value.
    type Call = (String, String, &'static str, u64);

    /// A fake Platform1: records each call, then answers with `answer(event)`.
    fn fake(
        answer: impl Fn(&'static str) -> Reply + Send + Sync + 'static,
    ) -> (Notify, Arc<Mutex<Vec<Call>>>) {
        let calls = Arc::new(Mutex::new(Vec::new()));
        let log = calls.clone();
        let notify: Notify = Arc::new(move |profile, scope, event, value| {
            log.lock().unwrap().push((profile, scope, event, value));
            answer(event)
        });
        (notify, calls)
    }

    fn reply(status: &'static str) -> Reply {
        Box::pin(async move { Ok(status.to_owned()) })
    }

    /// APP running for p1 with two own scopes, its lifecycle sent through `notify` (save wait
    /// `wait`, slack `slack`); the spawner's observer for its calls.
    fn running(notify: Notify, wait: Duration, slack: Duration) -> (Shared, String, FakeSpawner) {
        running_listed_in(notify, wait, slack, Duration::ZERO)
    }

    /// `running`, with a scope listing that takes `listing`.
    fn running_listed_in(
        notify: Notify,
        wait: Duration,
        slack: Duration,
        listing: Duration,
    ) -> (Shared, String, FakeSpawner) {
        let (shared, unit, spy, _) = running_with_outbox(notify, wait, slack, listing);
        (shared, unit, spy)
    }

    /// `running_listed_in`, and a second sender into the same outbox: a test queues a marker
    /// behind the core's notices and waits for it, so "nothing more was sent" is proved by the
    /// order of the queue, not by a sleep.
    fn running_with_outbox(
        notify: Notify,
        wait: Duration,
        slack: Duration,
        listing: Duration,
    ) -> (
        Shared,
        String,
        FakeSpawner,
        async_channel::Sender<LifecycleNotice>,
    ) {
        let unit = unit_name("ruya-p1", APP);
        let fake = FakeSpawner::new()
            .with_app(APP)
            .with_freeze_never(APP)
            .with_scopes(&unit, &[SCOPE_A, SCOPE_B])
            .with_scope_delay(listing);
        let spy = fake.observer();
        let spawner: DynSpawner = Box::new(fake);
        let (outbox, notices) = async_channel::unbounded();
        let session = Session::new(spawner, ProfileSnapshot::new(["p1".to_owned()]), vec![])
            .with_lifecycle(outbox.clone(), wait);
        let shared: Shared = Arc::new(Mutex::new(session));
        let (status, launched) = lock(&shared).launch(APP, "p1", 1, &[]);
        assert_eq!((status, launched.as_str()), (Status::Ok, unit.as_str()));
        lock(&shared).on_event(UnitEvent::Started { unit: unit.clone() });
        run(
            shared.clone(),
            notices,
            Link::new(notify, no_grant(), no_end(), slack),
        );
        (shared, unit, spy, outbox)
    }

    const ENTRY: &str = "0123456789abcdef0123456789abcdef";

    /// The launch of ENTRY by APP, and of APP's own item.
    fn rom() -> LaunchItem<'static> {
        LaunchItem::Rom(PlayChoice::made_by_a_test(APP, ENTRY))
    }

    fn own() -> LaunchItem<'static> {
        LaunchItem::Flatpak(APP)
    }

    /// One call the fake Platform1 got: a `GrantLaunch` as ("grant", profile, app, scope, rom),
    /// a `NotifyLifecycle` as ("notify", profile, scope, event, ""), an `EndLaunch` as ("end",
    /// profile, scope, "", "").
    type Seen = Arc<Mutex<Vec<[String; 5]>>>;

    /// APP launched for p1 with `item` and identified with SCOPE_A, the record sent through a
    /// Platform1 whose `GrantLaunch` answers `answer()` and whose `EndLaunch` answers "ok": what
    /// it saw, the spawner's observer, the unit and a second sender into the outbox (for a marker
    /// behind the core's notices).
    fn launched_and_identified(
        item: LaunchItem<'_>,
        answer: fn() -> Reply,
    ) -> (
        Seen,
        FakeSpawner,
        String,
        async_channel::Sender<LifecycleNotice>,
    ) {
        let (seen, spy, unit, outbox, _) = launched_within(item, answer, NOTIFY_SLACK);
        (seen, spy, unit, outbox)
    }

    /// `launched_and_identified` with the slack `slack`; also the core.
    fn launched_within(
        item: LaunchItem<'_>,
        answer: fn() -> Reply,
        slack: Duration,
    ) -> (
        Seen,
        FakeSpawner,
        String,
        async_channel::Sender<LifecycleNotice>,
        Shared,
    ) {
        let seen: Seen = Arc::default();
        let log = seen.clone();
        let notify: Notify = Arc::new(move |profile, scope, event, _| {
            log.lock().unwrap().push([
                "notify".into(),
                profile,
                scope,
                event.into(),
                String::new(),
            ]);
            reply("ok")
        });
        let log = seen.clone();
        let grant: Grant = Arc::new(move |profile, app, scope, rom| {
            log.lock()
                .unwrap()
                .push(["grant".into(), profile, app, scope, rom]);
            answer()
        });
        let log = seen.clone();
        let end: End = Arc::new(move |profile, scope| {
            log.lock()
                .unwrap()
                .push(["end".into(), profile, scope, String::new(), String::new()]);
            reply("ok")
        });
        let fake = FakeSpawner::new().with_app(APP);
        let spy = fake.observer();
        let spawner: DynSpawner = Box::new(fake);
        let (outbox, notices) = async_channel::unbounded();
        let session = Session::new(spawner, ProfileSnapshot::new(["p1".to_owned()]), vec![])
            .with_lifecycle(outbox.clone(), SAVE_WAIT);
        let shared: Shared = Arc::new(Mutex::new(session));
        let (status, unit) = lock(&shared).launch_item(item, "p1", 1, &[]);
        assert_eq!(status, Status::Ok);
        lock(&shared).on_event(UnitEvent::Started { unit: unit.clone() });
        lock(&shared).on_event(UnitEvent::Identified {
            unit: unit.clone(),
            scope: SCOPE_A.to_owned(),
        });
        run(
            shared.clone(),
            notices,
            Link::new(notify, grant, end, slack),
        );
        (seen, spy, unit, outbox, shared)
    }

    /// Queues an `Ended` of "marker.scope" behind everything sent so far and waits for it: what
    /// the sender did before is done.
    fn drained(seen: &Seen, outbox: &async_channel::Sender<LifecycleNotice>, unit: &str) {
        outbox
            .send_blocking(LifecycleNotice {
                instance: unit.to_owned(),
                profile: "p1".to_owned(),
                app_id: APP.to_owned(),
                event: LifecycleEvent::Ended,
                at: Instant::now(),
                scopes: vec!["marker.scope".to_owned()],
                rom: String::new(),
                regrant: false,
            })
            .unwrap();
        let start = Instant::now();
        while !seen.lock().unwrap().iter().any(|c| c[2] == "marker.scope") {
            assert!(start.elapsed() < Duration::from_secs(10), "never drained");
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    fn grant_of(rom: &str) -> [String; 5] {
        [
            "grant".into(),
            "p1".into(),
            APP.into(),
            SCOPE_A.into(),
            rom.into(),
        ]
    }

    /// ADR-048 A15.4 (RUY-1455): the launch record goes once the run is identified, for its
    /// instance scope, with the ROM of its `rom:<id>` item, ahead of its `Ended`.
    #[test]
    fn the_launch_record_follows_identify_and_comes_before_the_end() {
        let (seen, spy, unit, outbox) = launched_and_identified(rom(), || reply("ok"));
        drained(&seen, &outbox, &unit);
        let calls = seen.lock().unwrap().clone();
        assert_eq!(calls[0], grant_of(ENTRY), "{calls:?}");
        assert_eq!(
            calls.len(),
            2,
            "the record once, then the marker: {calls:?}"
        );
        assert!(!spy.calls().iter().any(|c| c.starts_with("refuse ")));
        // A launch without a ROM has its record too, with "".
        let (seen, _, unit, outbox) = launched_and_identified(own(), || reply("ok"));
        drained(&seen, &outbox, &unit);
        assert_eq!(seen.lock().unwrap()[0], grant_of(""));
    }

    /// A refused ROM record stops the run (`Spawner::refuse`, then `launch-failed`); Platform1
    /// down or refusing a record without a ROM never stops a launch (amendment (j)).
    #[test]
    fn a_refused_rom_record_stops_the_run_and_a_rom_less_one_does_not() {
        fn refused() -> Reply {
            reply("invalid-argument")
        }
        fn down() -> Reply {
            Box::pin(async { Err(zbus::Error::Failure("ServiceUnknown".into())) })
        }
        for (answer, with_rom, stops) in [
            (refused as fn() -> Reply, true, true),
            (down, true, true),
            (refused, false, false),
            (down, false, false),
        ] {
            let item = if with_rom { rom() } else { own() };
            let (seen, spy, unit, outbox) = launched_and_identified(item, answer);
            drained(&seen, &outbox, &unit);
            let refusals: Vec<String> = spy
                .calls()
                .into_iter()
                .filter(|c| c.starts_with("refuse "))
                .collect();
            let want = if stops {
                vec![format!("refuse {unit}")]
            } else {
                Vec::new()
            };
            assert_eq!(refusals, want, "rom {with_rom}");
        }
    }

    /// A Platform1 whose `GrantLaunch` no test here expects.
    fn no_grant() -> Grant {
        Arc::new(|_, _, _, _| Box::pin(async { Err(zbus::Error::Failure("unexpected".into())) }))
    }

    /// A Platform1 whose `EndLaunch` no test here expects.
    fn no_end() -> End {
        Arc::new(|_, _| Box::pin(async { Err(zbus::Error::Failure("unexpected".into())) }))
    }

    fn end_of(scope: &str) -> [String; 5] {
        [
            "end".into(),
            "p1".into(),
            scope.into(),
            String::new(),
            String::new(),
        ]
    }

    /// ADR-048 A15 amendment e (RUY-1630): the launch's end goes as `EndLaunch(profile, scope)`,
    /// after the grant and ahead of what follows it in the outbox (the run's `Ended`).
    #[test]
    fn the_launch_end_goes_after_the_grant_and_ahead_of_the_end() {
        let (seen, _, unit, outbox, shared) = launched_within(rom(), || reply("ok"), NOTIFY_SLACK);
        lock(&shared).on_event(UnitEvent::LaunchEnded {
            unit: unit.clone(),
            scope: SCOPE_A.to_owned(),
        });
        drained(&seen, &outbox, &unit);
        let calls = seen.lock().unwrap().clone();
        assert_eq!(calls.len(), 3, "grant, end, marker: {calls:?}");
        assert_eq!(calls[0], grant_of(ENTRY));
        assert_eq!(calls[1], end_of(SCOPE_A));
    }

    /// A grant without a ROM that got no answer in time (it may land late) leaves the run going,
    /// and its launch's end is still sent, so Platform1 ends a record that landed.
    #[test]
    fn a_launch_end_follows_a_grant_that_timed_out() {
        fn never() -> Reply {
            Box::pin(futures_lite::future::pending())
        }
        let slack = Duration::from_millis(50);
        let (seen, spy, unit, outbox, shared) = launched_within(own(), never, slack);
        lock(&shared).on_event(UnitEvent::LaunchEnded {
            unit: unit.clone(),
            scope: SCOPE_A.to_owned(),
        });
        drained(&seen, &outbox, &unit);
        let calls = seen.lock().unwrap().clone();
        assert_eq!(calls[0], grant_of(""));
        assert_eq!(calls[1], end_of(SCOPE_A), "{calls:?}");
        assert!(!spy.calls().iter().any(|c| c.starts_with("refuse ")));
    }

    /// ADR-048 A15 amendment k.1 and k.3 (RUY-1640): after a new owner of Platform1 the run's
    /// record goes again, behind its first grant, and the launch's end that comes later goes
    /// after it; the re-grant is refused here, with a ROM, and the run is not stopped.
    #[test]
    fn a_regrant_goes_in_order_and_its_refusal_never_stops_the_run() {
        static CALLS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        fn first_only() -> Reply {
            if CALLS.fetch_add(1, Ordering::SeqCst) == 0 {
                reply("ok")
            } else {
                reply("invalid-argument")
            }
        }
        let (seen, spy, unit, outbox, shared) = launched_within(rom(), first_only, NOTIFY_SLACK);
        assert_eq!(lock(&shared).platform_owner_changed(), 1);
        lock(&shared).on_event(UnitEvent::LaunchEnded {
            unit: unit.clone(),
            scope: SCOPE_A.to_owned(),
        });
        drained(&seen, &outbox, &unit);
        let calls = seen.lock().unwrap().clone();
        assert_eq!(calls.len(), 4, "grant, grant again, end, marker: {calls:?}");
        assert_eq!(
            calls[..3],
            [grant_of(ENTRY), grant_of(ENTRY), end_of(SCOPE_A)]
        );
        assert_eq!(CALLS.load(Ordering::SeqCst), 2);
        assert!(
            !spy.calls().iter().any(|c| c.starts_with("refuse ")),
            "a refused re-grant stops nothing: {:?}",
            spy.calls()
        );
    }

    /// How long after `start` the spawner was told to stop `unit` (within 10 s).
    fn stopped_after(spy: &FakeSpawner, unit: &str, start: Instant) -> Duration {
        let stop = format!("stop {unit}");
        while !spy.calls().contains(&stop) {
            assert!(start.elapsed() < Duration::from_secs(10), "never stopped");
            std::thread::sleep(Duration::from_millis(5));
        }
        start.elapsed()
    }

    fn wait_for_calls(calls: &Mutex<Vec<Call>>, n: usize) -> Vec<Call> {
        let start = Instant::now();
        loop {
            let now = calls.lock().unwrap().clone();
            if now.len() >= n {
                return now;
            }
            assert!(start.elapsed() < Duration::from_secs(10), "{now:?}");
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    #[test]
    fn a_hold_and_its_end_reach_every_own_scope_in_order() {
        let (notify, calls) = fake(|_| reply("ok"));
        let (shared, unit, _) = running(notify, SAVE_WAIT, NOTIFY_SLACK);
        let t0 = Instant::now();
        assert_eq!(lock(&shared).freeze(&unit, Some("p1"), t0), Status::Ok);
        assert_eq!(
            lock(&shared).thaw(&unit, Some("p1"), t0 + Duration::from_millis(40)),
            Status::Ok
        );
        let p = |scope: &str, event, value| ("p1".to_owned(), scope.to_owned(), event, value);
        assert_eq!(
            wait_for_calls(&calls, 4),
            [
                p(SCOPE_A, "background", 0),
                p(SCOPE_B, "background", 0),
                p(SCOPE_A, "resume", 40),
                p(SCOPE_B, "resume", 40),
            ]
        );
    }

    /// RUY-1154: the end of a run tells Platform1 that each of its scopes has ended (the scopes
    /// the run had: they cannot be listed any more), once.
    #[test]
    fn the_end_of_a_run_tells_every_scope_it_had_that_it_ended() {
        let (notify, calls) = fake(|_| reply("ok"));
        let (shared, unit, _, outbox) =
            running_with_outbox(notify, SAVE_WAIT, NOTIFY_SLACK, Duration::ZERO);
        lock(&shared).on_event(UnitEvent::Exited {
            unit: unit.clone(),
            code: 0,
            signaled: false,
            launch_failed: None,
        });
        let p = |scope: &str| ("p1".to_owned(), scope.to_owned(), "ended", 0);
        assert_eq!(wait_for_calls(&calls, 2), [p(SCOPE_A), p(SCOPE_B)]);
        // The same end again (an instance already gone) tells nothing more: a marker queued
        // behind whatever it made is the next call, so the queue drained without another one.
        lock(&shared).on_event(UnitEvent::Exited {
            unit: unit.clone(),
            code: 0,
            signaled: false,
            launch_failed: None,
        });
        outbox
            .send_blocking(LifecycleNotice {
                instance: unit,
                profile: "p1".to_owned(),
                app_id: APP.to_owned(),
                event: LifecycleEvent::Ended,
                at: Instant::now(),
                scopes: vec!["marker.scope".to_owned()],
                rom: String::new(),
                regrant: false,
            })
            .unwrap();
        assert_eq!(
            wait_for_calls(&calls, 3),
            [p(SCOPE_A), p(SCOPE_B), p("marker.scope")]
        );
    }

    #[test]
    fn an_absent_or_unregistered_platform_delays_no_stop() {
        let absent: fn(&'static str) -> Reply =
            |_| Box::pin(async { Err(zbus::Error::Failure("ServiceUnknown".into())) });
        let unregistered: fn(&'static str) -> Reply = |_| reply("not-registered");
        // No machine-speed bound: the save wait here is an hour, and nothing ticks the core, so
        // only the answers can release the SIGTERM. A stop that waited for the deadline (a sleep
        // or a wait on the absent path) would never come within `stopped_after`'s 10 s and fail
        // there, however fast or loaded the machine.
        let wait = Duration::from_secs(3600);
        let wait_ms = 3_600_000;
        // Close game and power off alike: the SIGTERM at once.
        for (answer, power_off) in [
            (absent, false),
            (unregistered, false),
            (absent, true),
            (unregistered, true),
        ] {
            let (notify, calls) = fake(answer);
            let (shared, unit, spy) = running(notify, wait, NOTIFY_SLACK);
            let start = Instant::now();
            if power_off {
                assert_eq!(lock(&shared).stop_all(Instant::now).len(), 1);
            } else {
                assert_eq!(lock(&shared).stop(&unit, Instant::now()), Status::Ok);
            }
            stopped_after(&spy, &unit, start);
            // Each scope is told what is left of the hour (the wait is the deadline, less what
            // the listing took: far under a minute).
            for call in wait_for_calls(&calls, 2) {
                assert_eq!(call.2, "stopping");
                assert!((wait_ms - 60_000..=wait_ms).contains(&call.3), "{call:?}");
            }
        }
    }

    #[test]
    fn the_sigterm_waits_for_the_save_of_a_registered_app() {
        let (saved_tx, saved_rx) = async_channel::bounded::<()>(1);
        // Each scope's Stopping is answered "saved" once the test lets one save. No sleep: the
        // test waits on two channels the fake fills. `polled` gets a unit each time a Stopping
        // future was polled and is still waiting; `answered` one when it got its save.
        let (polled_tx, polled_rx) = async_channel::unbounded::<()>();
        let (answered_tx, answered_rx) = async_channel::unbounded::<()>();
        let (notify, calls) = fake(move |event| {
            let saved = saved_rx.clone();
            let polled = polled_tx.clone();
            let answered = answered_tx.clone();
            match event {
                "stopping" => Box::pin(async move {
                    let mut recv = Box::pin(saved.recv());
                    let got = futures_lite::future::poll_fn(|cx| {
                        let poll = recv.as_mut().poll(cx);
                        if poll.is_pending() {
                            let _ = polled.try_send(());
                        }
                        poll
                    })
                    .await;
                    let _ = answered.try_send(());
                    got.map(|()| "saved".to_owned())
                        .map_err(|_| zbus::Error::Failure("closed".into()))
                }),
                _ => reply("ok"),
            }
        });
        let (shared, unit, spy) = running(notify, SAVE_WAIT, NOTIFY_SLACK);
        assert_eq!(lock(&shared).stop(&unit, Instant::now()), Status::Ok);
        // Both scopes were told Stopping and wait for a save (each polled once and waiting): the
        // stop can only follow the answers, which only this test gives.
        wait_for_calls(&calls, 2);
        for _ in 0..2 {
            polled_rx.recv_blocking().unwrap();
        }
        assert!(!spy.calls().contains(&format!("stop {unit}")), "saving");
        let start = Instant::now();
        // One scope saves; the core polls the other again and finds it waiting. Only then the
        // second save is given, so it cannot reach a future a stopping core has already left.
        saved_tx.send_blocking(()).unwrap();
        polled_rx.recv_blocking().unwrap();
        saved_tx.send_blocking(()).unwrap();
        assert!(stopped_after(&spy, &unit, start) < Duration::from_secs(1));
        // The stop followed both answers: a core that stops once one scope has answered drops
        // the other scope's future, which then never answers.
        assert_eq!(answered_rx.len(), 2, "the stop waited for both scopes");
    }

    #[test]
    fn a_slow_scope_listing_does_not_push_the_stop_past_the_deadline() {
        let (notify, calls) = fake(|_| reply("saved"));
        let wait = Duration::from_millis(300);
        let (shared, unit, spy) =
            running_listed_in(notify, wait, NOTIFY_SLACK, Duration::from_secs(3));
        let start = Instant::now();
        assert_eq!(lock(&shared).stop_all(Instant::now).len(), 1);
        let after = stopped_after(&spy, &unit, start);
        assert!(after >= wait, "{after:?}");
        assert!(after < wait + Duration::from_millis(300), "{after:?}");
        assert!(
            calls.lock().unwrap().is_empty(),
            "listed too late: no Stopping"
        );
    }

    #[test]
    fn a_platform_that_never_answers_holds_the_stop_for_the_deadline_only() {
        let (notify, _) = fake(|_| Box::pin(futures_lite::future::pending()));
        let wait = Duration::from_millis(300);
        let slack = Duration::from_millis(400);
        let (shared, unit, spy) = running(notify, wait, slack);
        let start = Instant::now();
        assert_eq!(lock(&shared).stop(&unit, Instant::now()), Status::Ok);
        let after = stopped_after(&spy, &unit, start);
        assert!(after >= wait, "{after:?}");
        // The slack never adds to a Stopping's deadline (it is longer than the margin here).
        assert!(after < wait + Duration::from_millis(300), "{after:?}");
        // A freeze and a thaw never wait for Platform1: the core answers at once, the notices go
        // from the sender's thread.
        let (notify, _) = fake(|_| Box::pin(futures_lite::future::pending()));
        let (shared, unit, _) = running(notify, wait, slack);
        let start = Instant::now();
        assert_eq!(lock(&shared).freeze(&unit, Some("p1"), start), Status::Ok);
        assert_eq!(lock(&shared).thaw(&unit, Some("p1"), start), Status::Ok);
        assert!(start.elapsed() < Duration::from_millis(100));
    }
}
