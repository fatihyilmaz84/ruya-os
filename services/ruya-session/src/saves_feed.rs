//! The saves agent's runs for `ruya-saves` (ADR-067, RUY-146): the adapter of `saves_runs.rs`. It calls `org.ruyaos.Saves1`,
//! follows its signals and its owner, and carries a run out as a transient unit of the profile's manager
//! (`spawner::saves_run_command`). Linux and system mode only; the carrying out ([`run_agent`]) is tested on every
//! host.
//!
//! The answer of a run is what code of the player's own user printed. It is held to its size and its time here and goes on
//! byte for byte: `ruya-saves` reads it.

use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use async_channel::{Receiver, Sender};
use futures_lite::StreamExt;
use zbus::{Connection, MatchRule, Message, MessageStream};

use crate::apps::{AppTable, APPS_DIR};
use crate::bounded::{run_bounded, run_bounded_status, run_watched};
use crate::dbus::{lock, owner_rule, Shared};
use crate::runner_choice::ask_within;
use crate::saves_runs::{Ended, Feed, Gate, Host, Run, RunKind, Service, Taken, Trigger};
use crate::spawner::{
    list_saves_units_command, saves_run_command, saves_state_command, saves_unit_works,
    saves_units, stop_saves_command, EXIT_NAMESPACE,
};

const SAVES_NAME: &str = "org.ruyaos.Saves1";
const SAVES_PATH: &str = "/org/ruyaos/Saves1";

/// How long a call to Saves1 may take: a start of the service, and what it asks of others before a run (3 s).
const CALL_LIMIT: Duration = Duration::from_secs(10);
/// The same for a result: 32 MiB are read before the answer.
const PUT_LIMIT: Duration = Duration::from_secs(30);
/// How long one `systemctl` may take; the first one of a sign-in may have to start the profile's manager.
const SYSTEMCTL_LIMIT: Duration = Duration::from_secs(10);

/// Runs forever: follows `ruya-saves` and gives it what it asks for. `triggers` is the receiving end of `gate`. Run it on a
/// thread of its own, as `library_feed` is.
pub async fn feed_saves(
    connection: Connection,
    session: Shared,
    gate: Arc<Gate>,
    triggers: Receiver<Trigger>,
) {
    let heard = match watch(&connection, gate.triggers()).await {
        Ok(heard) => heard,
        Err(err) => return eprintln!("ruya-session: cannot follow Saves1: {err}"),
    };
    let console = Console {
        session,
        gate: gate.clone(),
    };
    let feed = Feed::new(gate, Bus(connection), console);
    futures_lite::future::zip(heard, feed.follow(triggers)).await;
    eprintln!("ruya-session: the bus closed, Saves1 is not followed");
}

/// Subscribes to the signals of Saves1 and the changes of its owner; the future hands them on as triggers. Subscribed
/// first, so that no signal of the first sign-in is missed.
async fn watch(
    connection: &Connection,
    triggers: Sender<Trigger>,
) -> zbus::Result<impl std::future::Future<Output = ()>> {
    let signal = async |member: &'static str| {
        let rule = MatchRule::builder()
            .msg_type(zbus::message::Type::Signal)
            .sender(SAVES_NAME)?
            .path(SAVES_PATH)?
            .interface(SAVES_NAME)?
            .member(member)?
            .build();
        MessageStream::for_match_rule(rule, connection, None).await
    };
    let owner = owner_rule(SAVES_NAME)?;
    let owner = MessageStream::for_match_rule(owner, connection, None).await?;
    let (wanted, unwanted) = (signal("RunWanted").await?, signal("RunUnwanted").await?);
    let owners = owner.filter_map(|msg| {
        let (_, old, new): (String, String, String) = msg.ok()?.body().deserialize().ok()?;
        Some(Trigger::Owner { old, new })
    });
    let wanted = wanted.filter_map(|msg| {
        let (run, from) = run_of(&msg.ok()?)?;
        Some(Trigger::Wanted { run, from })
    });
    let unwanted = unwanted.filter_map(|msg| {
        let (run, from) = run_of(&msg.ok()?)?;
        Some(Trigger::Unwanted { run, from })
    });
    let mut all = futures_lite::stream::or(owners, futures_lite::stream::or(unwanted, wanted));
    Ok(async move {
        while let Some(trigger) = all.next().await {
            if triggers.send(trigger).await.is_err() {
                return;
            }
        }
    })
}

/// The run a signal names, and the process that sent it.
fn run_of(msg: &Message) -> Option<(String, String)> {
    let from = msg.header().sender()?.to_string();
    Some((msg.body().deserialize().ok()?, from))
}

/// Saves1 on the system bus.
struct Bus(Connection);

impl Bus {
    async fn call<B>(
        &self,
        limit: Duration,
        to: &str,
        method: &str,
        body: &B,
    ) -> Result<Message, String>
    where
        B: zbus::export::serde::ser::Serialize + zbus::zvariant::DynamicType,
    {
        let call = self
            .0
            .call_method(Some(to), SAVES_PATH, Some(SAVES_NAME), method, body);
        ask_within(limit, call).await
    }

    async fn status<B>(
        &self,
        limit: Duration,
        to: &str,
        method: &str,
        body: &B,
    ) -> Result<String, String>
    where
        B: zbus::export::serde::ser::Serialize + zbus::zvariant::DynamicType,
    {
        let reply = self.call(limit, to, method, body).await?;
        reply.body().deserialize().map_err(|e| e.to_string())
    }
}

impl Service for Bus {
    async fn sign_in(
        &self,
        profile: &str,
        running: Vec<String>,
        skip: Vec<String>,
    ) -> Result<(String, String), String> {
        let body = (profile, running, skip);
        let reply = self.call(CALL_LIMIT, SAVES_NAME, "SignedIn", &body).await?;
        let header = reply.header();
        let from = header.sender().ok_or("a reply of nobody")?.to_string();
        let status = reply.body().deserialize().map_err(|e| e.to_string())?;
        Ok((status, from))
    }

    async fn sign_out(&self) -> Result<(), String> {
        const BUS: &str = "org.freedesktop.DBus";
        let asked = self.0.call_method(
            Some(BUS),
            "/org/freedesktop/DBus",
            Some(BUS),
            "GetNameOwner",
            &SAVES_NAME,
        );
        let Ok(owner) = ask_within(CALL_LIMIT, asked).await else {
            // It does not run, and is not started to be told that nobody is there.
            return Ok(());
        };
        let owner: String = owner.body().deserialize().map_err(|e| e.to_string())?;
        let nobody = ("", Vec::<String>::new(), Vec::<String>::new());
        self.status(CALL_LIMIT, &owner, "SignedIn", &nobody)
            .await
            .map(|_| ())
    }

    async fn app_started(&self, to: &str, profile: &str, app: &str) -> Result<String, String> {
        self.status(CALL_LIMIT, to, "AppStarted", &(profile, app))
            .await
    }

    async fn app_ended(
        &self,
        to: &str,
        profile: &str,
        app: &str,
        clean: bool,
    ) -> Result<String, String> {
        self.status(CALL_LIMIT, to, "AppEnded", &(profile, app, clean))
            .await
    }

    async fn take_run(&self, to: &str, run: &str) -> Result<Taken, String> {
        let reply = self.call(CALL_LIMIT, to, "TakeRun", &run).await?;
        let (status, profile, app, kind, request) =
            reply.body().deserialize().map_err(|e| e.to_string())?;
        Ok(Taken {
            status,
            profile,
            app,
            kind,
            request,
        })
    }

    async fn put_result(
        &self,
        to: &str,
        run: &str,
        ended: Ended,
        data: Vec<u8>,
    ) -> Result<String, String> {
        self.status(PUT_LIMIT, to, "PutResult", &(run, ended.word(), data))
            .await
    }
}

/// The session, the image's app table and the profiles' managers.
struct Console {
    session: Shared,
    gate: Arc<Gate>,
}

impl Host for Console {
    fn is_ready(&self, profile: &str) -> bool {
        let user = ruya_ids::user_of(profile);
        let args = match list_saves_units_command(&user) {
            Ok(args) => args,
            Err(err) => {
                eprintln!("ruya-session: {err}");
                return false;
            }
        };
        let Some(listing) = run_bounded(&args, SYSTEMCTL_LIMIT) else {
            return false;
        };
        let left = self.gate.leftovers(profile, saves_units(&listing));
        if let (false, Ok(args)) = (left.is_empty(), stop_saves_command(&user, &left)) {
            eprintln!("ruya-session: stopping what an earlier run of this service left: {left:?}");
            run_bounded(&args, SYSTEMCTL_LIMIT);
        }
        true
    }

    fn running(&self, profile: &str) -> Vec<String> {
        lock(&self.session).running_apps(profile)
    }

    fn skip(&self) -> Vec<String> {
        AppTable::load(Path::new(APPS_DIR)).without_saves()
    }

    fn carry_out(&self, run: Run, request: String) {
        std::thread::spawn(move || {
            let commands = match Commands::of(&run) {
                Ok(commands) => commands,
                Err(err) => {
                    eprintln!("ruya-session: no saves run: {err}");
                    return run.finish(Ended::Failed, Vec::new());
                }
            };
            let began = Instant::now();
            let kind = run.place.kind;
            let bounds = Bounds::of(kind);
            let cancelled = || run.is_cancelled();
            let (ended, data) = run_agent(&commands, request.as_bytes(), &bounds, &cancelled);
            eprintln!(
                "ruya-session: {} of {}: {}, {} bytes, {} ms",
                run.unit,
                run.place.profile,
                ended.word(),
                data.len(),
                began.elapsed().as_millis()
            );
            run.finish(ended, data);
        });
    }
}

/// The commands of one run.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Commands {
    pub run: Vec<String>,
    /// Stops the unit and waits until it is gone.
    pub stop: Vec<String>,
    /// Prints the unit's `ActiveState`.
    pub state: Vec<String>,
}

impl Commands {
    fn of(run: &Run) -> Result<Commands, String> {
        let user = ruya_ids::user_of(&run.place.profile);
        let unit = &run.unit;
        Ok(Commands {
            run: saves_run_command(&user, unit, run.place.kind, &run.place.app)?,
            stop: stop_saves_command(&user, std::slice::from_ref(unit))?,
            state: saves_state_command(&user, unit)?,
        })
    }
}

/// How long and how much.
#[derive(Debug, Clone, Copy)]
pub struct Bounds {
    /// Then the unit is stopped (it has its own `RuntimeMaxSec`, a little shorter).
    pub time: Duration,
    /// Then its client is given up too.
    pub last: Duration,
    /// How long after a stop that ended nothing the next one follows: the first may come before the unit exists.
    pub stop_again: Duration,
    pub answer: usize,
}

impl Bounds {
    /// Under the 30 s that `ruya-saves` gives a run on top of its time.
    fn of(kind: RunKind) -> Bounds {
        Bounds {
            time: kind.time() + Duration::from_secs(5),
            last: kind.time() + Duration::from_secs(20),
            stop_again: Duration::from_millis(200),
            answer: kind.max_answer(),
        }
    }
}

/// Carries a run out and says what came of it, with the answer of one that is done. A run that is cancelled, or takes too
/// long, ends by its **unit**: ending the client would leave the agent at work (RUY-136). Blocks.
pub fn run_agent(
    commands: &Commands,
    request: &[u8],
    bounds: &Bounds,
    cancelled: &dyn Fn() -> bool,
) -> (Ended, Vec<u8>) {
    let nothing = |ended| (ended, Vec::new());
    if cancelled() {
        return nothing(Ended::Cancelled);
    }
    let stop = || {
        // It says nothing new: when the unit is not there (yet), the client tells.
        run_bounded_status(&commands.stop, SYSTEMCTL_LIMIT);
    };
    let began = Instant::now();
    let mut stopped: Option<Instant> = None;
    let mut why = Ended::Failed;
    let ran = run_watched(
        &commands.run,
        Some(request),
        bounds.last,
        bounds.answer,
        || {
            let wanted = cancelled();
            let due = stopped.is_none_or(|at| at.elapsed() >= bounds.stop_again);
            if due && (wanted || began.elapsed() >= bounds.time) {
                if wanted {
                    why = Ended::Cancelled;
                }
                stop();
                stopped = Some(Instant::now());
            }
        },
    );
    if stopped.is_some() {
        // systemd calls an end by its own SIGTERM a success, so the exit code says nothing here.
        return nothing(why);
    }
    let Some(ran) = ran else {
        // Too much of an answer, or a client that could not be followed: the unit may still be there.
        stop();
        return nothing(Ended::Failed);
    };
    match ran.code {
        Some(0) => (Ended::Done, ran.out),
        Some(EXIT_NAMESPACE) => nothing(Ended::NoData),
        _ => {
            // systemd-run ends the same way when the name is taken and when the agent failed. Its own unit is gone
            // by now, so one that works is another's.
            let state = run_bounded_status(&commands.state, SYSTEMCTL_LIMIT);
            let taken = state.is_some_and(|(_, state)| saves_unit_works(&state));
            nothing(if taken { Ended::Busy } else { Ended::Failed })
        }
    }
}

#[cfg(test)]
#[path = "saves_feed_tests.rs"]
mod tests;
