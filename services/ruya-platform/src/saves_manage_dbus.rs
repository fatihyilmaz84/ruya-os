//! The saves door on D-Bus (`org.ruyaos.Platform1.SavesManage`, ADR-067 point 4, RUY-2208): a thin adapter
//! over the pure core (`saves_manage.rs`), which admits the image's Saves app alone. Its members go to Saves1
//! through one client ([`SavesClient`]), and what Saves1 announces reaches the app through one follower
//! ([`watch_saves`] reads it off the bus, [`follow_saves`] runs `saves_manage::Follower` and sends its
//! signals). The journal hears a member and a status, never whose saves or which.

use std::sync::Arc;
use std::time::Instant;

use serde::de::DeserializeOwned;
use serde::Serialize;
use zbus::message::Header;
use zbus::object_server::SignalEmitter;
use zbus::zvariant::{DynamicType, Type};
use zbus::{interface, Connection, MatchRule};

use crate::dbus::{answered, for_app, AppCall, Shared, OBJECT_PATH};
use crate::follow;
use crate::roms_dbus::unicast;
use crate::saves::{Games, Page, Saves, SavesRecord, SavesStatus};
use crate::saves_manage::{self, Announced, AppNames, Change, Follower, Signal};
use crate::Status;

pub const SAVES_NAME: &str = "org.ruyaos.Saves1";
pub const SAVES_PATH: &str = "/org/ruyaos/Saves1";

// ---- Saves1 on the bus ----

/// Saves1 on the door's own connection. A call that fails on the bus, a status it does not know or a reply of
/// another shape is `failed` (fail closed).
pub struct SavesClient {
    conn: Connection,
}

impl SavesClient {
    pub fn new(conn: Connection) -> SavesClient {
        SavesClient { conn }
    }

    /// What `member` answered; `status_of` finds the status in it.
    async fn call<B, R>(
        &self,
        member: &str,
        body: &B,
        status_of: impl Fn(&R) -> &str,
    ) -> Result<R, SavesStatus>
    where
        B: Serialize + DynamicType,
        R: DeserializeOwned + Type,
    {
        let failed = |err: zbus::Error| {
            eprintln!("ruya-platform: Saves1.{member}: {err}");
            SavesStatus::Failed
        };
        let name = Some(SAVES_NAME);
        let call = self.conn.call_method(name, SAVES_PATH, name, member, body);
        let reply = call.await.map_err(failed)?;
        let answer: R = reply.body().deserialize().map_err(failed)?;
        match SavesStatus::parse(status_of(&answer)) {
            SavesStatus::Ok => Ok(answer),
            refused => {
                eprintln!("ruya-platform: Saves1.{member}: {}", refused.as_str());
                Err(refused)
            }
        }
    }

    /// A page of what `of` (a game, or an app) has.
    async fn page(
        &self,
        member: &str,
        profile: &str,
        of: &str,
        (offset, limit): (u32, u32),
    ) -> Result<Page, SavesStatus> {
        type Answer = (String, u32, Vec<SavesRecord>);
        let body = (profile, of, offset, limit);
        let (_, total, records) = self.call(member, &body, |a: &Answer| &a.0).await?;
        Ok(Page { total, records })
    }

    /// The id of the job `member` started.
    async fn job<B: Serialize + DynamicType>(
        &self,
        member: &str,
        body: &B,
    ) -> Result<String, SavesStatus> {
        let (_, job) = self.call(member, body, |a: &(String, String)| &a.0).await?;
        Ok(job)
    }
}

impl Saves for SavesClient {
    async fn list_games(
        &self,
        profile: &str,
        offset: u32,
        limit: u32,
    ) -> Result<Games, SavesStatus> {
        type Answer = (String, u32, Vec<SavesRecord>, Vec<SavesRecord>, SavesRecord);
        let body = (profile, offset, limit);
        let (_, total, games, apps, summary) =
            self.call("ListGames", &body, |a: &Answer| &a.0).await?;
        Ok(Games {
            total,
            games,
            apps,
            summary,
        })
    }
    async fn list_slots(
        &self,
        profile: &str,
        game: &str,
        offset: u32,
        limit: u32,
    ) -> Result<Page, SavesStatus> {
        self.page("ListSlots", profile, game, (offset, limit)).await
    }
    async fn list_versions(
        &self,
        profile: &str,
        game: &str,
        offset: u32,
        limit: u32,
    ) -> Result<Page, SavesStatus> {
        self.page("ListVersions", profile, game, (offset, limit))
            .await
    }
    async fn list_damaged(
        &self,
        profile: &str,
        app: &str,
        offset: u32,
        limit: u32,
    ) -> Result<Page, SavesStatus> {
        self.page("ListDamaged", profile, app, (offset, limit))
            .await
    }
    async fn list_jobs(&self, profile: &str) -> Result<Vec<SavesRecord>, SavesStatus> {
        type Answer = (String, Vec<SavesRecord>);
        let (_, jobs) = self
            .call("ListJobs", &(profile,), |a: &Answer| &a.0)
            .await?;
        Ok(jobs)
    }
    async fn keep(&self, profile: &str, game: &str) -> Result<String, SavesStatus> {
        self.job("Keep", &(profile, game)).await
    }
    async fn set_kept(
        &self,
        profile: &str,
        version: &str,
        kept: bool,
    ) -> Result<String, SavesStatus> {
        self.job("SetKept", &(profile, version, kept)).await
    }
}

// ---- following Saves1 ----

/// One of Saves1's signals as the follower takes it; `None` for another member or a body not of its
/// shape (logged).
fn announced_of(msg: &zbus::Message) -> Option<Announced> {
    let header = msg.header();
    let body = msg.body();
    let member = header.member()?.as_str();
    let read = match member {
        "GamesChanged" => body
            .deserialize::<(String, Vec<String>)>()
            .map(|(profile, games)| Announced::GamesChanged { profile, games }),
        "JobChanged" => body
            .deserialize::<(String, SavesRecord)>()
            .map(|(profile, job)| Announced::JobChanged { profile, job }),
        _ => return None,
    };
    read.map_err(|err| eprintln!("ruya-platform: Saves1.{member}: not its shape: {err}"))
        .ok()
}

/// Reads what Saves1 announces off the bus into `to`, for as long as the bus is up ([`follow::watch`]): its
/// GamesChanged and JobChanged (the two the bus policy lets this user receive: `signal_followers`) and a new owner
/// of its name (`Restarted`). FullChanged is not needed: Saves1 sends a GamesChanged with it.
pub async fn watch_saves(connection: Connection, to: async_channel::Sender<Announced>) {
    let signals = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(SAVES_NAME)
        .and_then(|b| b.path(SAVES_PATH))
        .and_then(|b| b.interface(SAVES_NAME))
        .map(|b| b.build());
    let restarted = || Announced::Restarted;
    follow::watch(
        &connection,
        SAVES_NAME,
        signals,
        announced_of,
        restarted,
        to,
    )
    .await;
}

/// Sends `signal` to its connections alone (unicast: the message names its destination).
async fn send(conn: &Connection, signal: Signal) {
    let Ok(emitter) = SignalEmitter::new(conn, OBJECT_PATH) else {
        return;
    };
    for (name, to) in unicast(&emitter, &signal.names) {
        let sent = match &signal.change {
            Change::Games(games) => to.games_changed(games).await,
            Change::Job(job) => to.job_changed(job).await,
        };
        if let Err(err) = sent {
            eprintln!("ruya-platform: a SavesManage signal not sent to {name}: {err}");
        }
    }
}

/// The saves door's one follower of Saves1 (`saves_manage::Follower`), for as long as `announced` is open: each
/// announcement as it comes, a held job change when its interval is over, each sent to the admitted Saves app of
/// that moment. It never calls Saves1, which a call would start.
pub async fn follow_saves(
    conn: Connection,
    core: Shared,
    announced: async_channel::Receiver<Announced>,
) {
    let mut follower = Follower::default();
    loop {
        let now = Instant::now;
        let signals = match follow::next(&announced, follower.next_due()).await {
            Ok(Some(a)) => follower.take(&core, a, now()).into_iter().collect(),
            Ok(None) => follower.due(&core, now()),
            Err(_) => return,
        };
        for signal in signals {
            send(&conn, signal).await;
        }
    }
}

// ---- the interface ----

/// `org.ruyaos.Platform1.SavesManage` over the core, `S`, Saves1, and `N`, the library's names of apps.
pub struct SavesManageIface<S, N> {
    core: Shared,
    saves: Arc<S>,
    names: Arc<N>,
}

impl<S, N> SavesManageIface<S, N> {
    pub fn new(core: Shared, saves: Arc<S>, names: Arc<N>) -> Self {
        SavesManageIface { core, saves, names }
    }
}

/// A page's answer as the bus carries it.
fn page_answer(page: Result<Page, Status>) -> (String, u32, Vec<SavesRecord>) {
    let (status, Page { total, records }) = answered(page);
    (status, total, records)
}

#[interface(name = "org.ruyaos.Platform1.SavesManage")]
impl<S: Saves + 'static, N: AppNames + 'static> SavesManageIface<S, N> {
    async fn list_games(
        &self,
        offset: u32,
        limit: u32,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, u32, Vec<SavesRecord>, Vec<SavesRecord>, SavesRecord) {
        let (status, games) = answered(for_app!(self, &header, conn, Err, |caller| {
            saves_manage::list_games(
                &self.core,
                &*self.saves,
                &*self.names,
                &caller,
                (offset, limit),
                Instant::now(),
            )
        }));
        (status, games.total, games.games, games.apps, games.summary)
    }

    async fn list_slots(
        &self,
        game: &str,
        offset: u32,
        limit: u32,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, u32, Vec<SavesRecord>) {
        let page = (offset, limit);
        page_answer(for_app!(self, &header, conn, Err, |caller| {
            saves_manage::list_slots(
                &self.core,
                &*self.saves,
                &caller,
                game,
                page,
                Instant::now(),
            )
        }))
    }

    async fn list_versions(
        &self,
        game: &str,
        offset: u32,
        limit: u32,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, u32, Vec<SavesRecord>) {
        let page = (offset, limit);
        page_answer(for_app!(self, &header, conn, Err, |caller| {
            saves_manage::list_versions(
                &self.core,
                &*self.saves,
                &caller,
                game,
                page,
                Instant::now(),
            )
        }))
    }

    async fn list_damaged(
        &self,
        app: &str,
        offset: u32,
        limit: u32,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, u32, Vec<SavesRecord>) {
        let page = (offset, limit);
        page_answer(for_app!(self, &header, conn, Err, |caller| {
            saves_manage::list_damaged(&self.core, &*self.saves, &caller, app, page, Instant::now())
        }))
    }

    async fn list_jobs(
        &self,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, Vec<SavesRecord>) {
        answered(for_app!(self, &header, conn, Err, |caller| {
            saves_manage::list_jobs(&self.core, &*self.saves, &caller, Instant::now())
        }))
    }

    async fn keep(
        &self,
        game: &str,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, String) {
        answered(for_app!(self, &header, conn, Err, |caller| {
            saves_manage::keep(&self.core, &*self.saves, &caller, game, Instant::now())
        }))
    }

    async fn set_kept(
        &self,
        version: &str,
        kept: bool,
        #[zbus(header)] header: Header<'_>,
        #[zbus(connection)] conn: &Connection,
    ) -> (String, String) {
        answered(for_app!(self, &header, conn, Err, |caller| {
            saves_manage::set_kept(
                &self.core,
                &*self.saves,
                &caller,
                version,
                kept,
                Instant::now(),
            )
        }))
    }

    /// Saves1's GamesChanged passed on ([`follow_saves`]) without its profile; empty after a restart of Saves1.
    #[zbus(signal)]
    pub async fn games_changed(emitter: &SignalEmitter<'_>, games: &[String]) -> zbus::Result<()>;

    /// Saves1's JobChanged passed on ([`follow_saves`]), paced and rebuilt (`saves_manage::Follower`).
    #[zbus(signal)]
    pub async fn job_changed(emitter: &SignalEmitter<'_>, job: &SavesRecord) -> zbus::Result<()>;
}

#[cfg(test)]
mod tests {
    use super::*;

    fn signal<B: Serialize + DynamicType>(member: &str, body: &B) -> zbus::Message {
        zbus::Message::signal(SAVES_PATH, SAVES_NAME, member)
            .expect("a message")
            .build(body)
            .expect("built")
    }

    /// The two signals are read, a third and one of another shape are not.
    #[test]
    fn what_saves1_announces_is_read_by_its_shape() {
        let games = vec!["0".repeat(32)];
        match announced_of(&signal("GamesChanged", &("p1", &games))) {
            Some(Announced::GamesChanged { profile, games: g }) => {
                assert_eq!((profile.as_str(), g), ("p1", games));
            }
            other => panic!("{other:?}"),
        }
        let job = SavesRecord::from([("id".to_owned(), 1u32.into())]);
        match announced_of(&signal("JobChanged", &("p1", &job))) {
            Some(Announced::JobChanged { profile, job: j }) => {
                assert_eq!((profile.as_str(), j), ("p1", job));
            }
            other => panic!("{other:?}"),
        }
        assert!(announced_of(&signal("JobChanged", &"p1")).is_none());
        assert!(announced_of(&signal("RunWanted", &"r1")).is_none());
    }
}
