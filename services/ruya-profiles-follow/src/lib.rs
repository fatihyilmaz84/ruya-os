//! Follows Profiles1 (`org.ruyaos.Profiles1`) for as long as the bus is up: with the active profile
//! ([`follow`]) or only who exists, for a service that may not read it ([`follow_directory`],
//! ADR-062). Everything that listens to a signal is here; what only reads is
//! `ruya-profiles-client`, so a crate's dependency says which right it needs: the lint
//! (`lint-bus-policies.ps1` rule 6) counts a crate that depends on this one as a follower.
//! `ruya-notifications` and `ruya-platform` use [`follow`], `ruya-library` [`follow_directory`];
//! [`follow_answers`] also serves a service kept in line with another one.

use std::future::Future;
use std::time::Duration;

use futures_lite::{Stream, StreamExt};
use ruya_profiles_client::{directory, fetch, Directory, NAME, PATH};
use zbus::{Connection, MatchRule, Message, MessageStream};

/// Profiles1's signal `member` of `interface`.
async fn signal(
    connection: &Connection,
    interface: &'static str,
    member: &'static str,
) -> zbus::Result<MessageStream> {
    let rule = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(NAME)
        .path(PATH)
        .interface(interface)
        .member(member)
        .build()?;
    MessageStream::for_match_rule(rule, connection, None).await
}

/// What says that the directory may have changed: ProfilesChanged (profiles and guests made or
/// removed), and Profiles1's name changing its owner.
async fn directory_changes(
    connection: &Connection,
) -> zbus::Result<impl Stream<Item = zbus::Result<Message>> + Unpin> {
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")
        .member("NameOwnerChanged")
        .arg(0, NAME)
        .build()?;
    let changed = signal(connection, NAME, "ProfilesChanged").await?;
    let owner = MessageStream::for_match_rule(owner, connection, None).await?;
    Ok(changed.or(owner))
}

/// Follows Profiles1 for as long as the bus is up: reads it now and again on its ActiveProfile
/// change, ProfilesChanged (profiles and guests made or removed) and its name coming back, and
/// hands each answer to `apply(active, directory)`. While Profiles1 does not answer it is asked every
/// `retry`; the caller never exits for it. `answering` is whether it answered last (a change is
/// logged as `who`, once each way). Returns when the bus closes.
pub async fn follow<F, Fut>(
    connection: &Connection,
    who: &str,
    retry: Duration,
    answering: bool,
    mut apply: F,
) where
    F: FnMut(String, Directory) -> Fut,
    Fut: Future<Output = ()>,
{
    let changes = async {
        let active = signal(
            connection,
            "org.freedesktop.DBus.Properties",
            "PropertiesChanged",
        )
        .await?;
        Ok(active.or(directory_changes(connection).await?))
    }
    .await;
    let read = || fetch(connection);
    let apply = |(active, dir)| apply(active, dir);
    follow_answers(who, "Profiles1", retry, answering, changes, read, apply).await;
}

/// [`follow`] without the active profile, for a service that keeps something per profile and drops
/// what belongs to nobody (ADR-062): ListProfiles and ListGuests now and again on ProfilesChanged
/// and on the name coming back. It reads no property and follows no PropertiesChanged.
///
/// `held` says, before each read, whose state the service holds; `apply` gets that with the answer.
/// Only what was held before the read may be dropped: a profile made between the two calls is in
/// neither list, and what it stored meanwhile must stay. `apply` gets whole answers only: no
/// answer, an error or one list of the two never reaches it.
pub async fn follow_directory<H, HFut, T, F, Fut>(
    connection: &Connection,
    who: &str,
    retry: Duration,
    answering: bool,
    held: H,
    mut apply: F,
) where
    H: Fn() -> HFut,
    HFut: Future<Output = T>,
    F: FnMut(T, Directory) -> Fut,
    Fut: Future<Output = ()>,
{
    let changes = directory_changes(connection).await;
    let read = || async {
        let before = held().await;
        Ok((before, directory(connection).await?))
    };
    let apply = |(before, dir)| apply(before, dir);
    follow_answers(who, "Profiles1", retry, answering, changes, read, apply).await;
}

/// The loop of [`follow`] and [`follow_directory`], also for what a service keeps in line with
/// another service (`service`, its name in the log): `read` now and again on each of `changes`, each
/// good answer to `apply`; every `retry` while there is none.
pub async fn follow_answers<S, T, R, RFut, F, Fut>(
    who: &str,
    service: &str,
    retry: Duration,
    mut answering: bool,
    changes: zbus::Result<S>,
    read: R,
    mut apply: F,
) where
    S: Stream<Item = zbus::Result<Message>> + Unpin,
    R: Fn() -> RFut,
    RFut: Future<Output = zbus::Result<T>>,
    F: FnMut(T) -> Fut,
    Fut: Future<Output = ()>,
{
    let mut changes = match changes {
        Ok(changes) => changes,
        Err(err) => return eprintln!("{who}: cannot follow {service}: {err}"),
    };
    loop {
        // Read after the streams are set up, so no change is missed in between.
        match read().await {
            Ok(answer) => {
                if !answering {
                    eprintln!("{who}: {service} answers again");
                }
                answering = true;
                apply(answer).await;
            }
            Err(err) => {
                if answering {
                    eprintln!(
                        "{who}: {service} not readable, asking again every {} s: {err}",
                        retry.as_secs()
                    );
                }
                answering = false;
            }
        }
        let next = async { changes.next().await.is_some() };
        let up = if answering {
            next.await
        } else {
            futures_lite::future::or(next, async {
                async_io::Timer::after(retry).await;
                true
            })
            .await
        };
        if !up {
            return eprintln!("{who}: the bus closed, {service} is not followed");
        }
    }
}
