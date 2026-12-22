//! The installed apps from ruya-library: `Library1.InstalledApps`, the one method of it that
//! ruya-platform may call, and `InstalledAppsChanged`, the one signal it may receive (ADR-064 point
//! 3; image/security-baseline.json `method_callers` and `signal_followers`).

use std::sync::Arc;
use std::time::Duration;

use futures_lite::StreamExt;
use ruya_flatpak::maker::Build;
use ruya_flatpak::{valid_app_id, valid_checksum};
use zbus::{Connection, MatchRule, Message, MessageStream};

use crate::builds::{AppList, Apps};
use crate::dbus::Shared;

pub const LIBRARY_NAME: &str = "org.ruyaos.Library1";
pub const LIBRARY_PATH: &str = "/org/ruyaos/Library1";
/// While Library1 has no complete list it is asked again this often.
const RETRY: Duration = Duration::from_secs(5);

/// A row of `InstalledApps`: app id, installation, commit ("": its build cannot be told now), maker
/// ("" for nobody).
type Row = (String, String, String, String);

/// The list of an `InstalledApps` answer; `None` unless it is `ok` and every row is well formed (a
/// row that was dropped would read as a removed app).
pub fn apps_of(status: &str, rows: Vec<Row>) -> Option<Apps> {
    if status != "ok" {
        return None;
    }
    rows.into_iter()
        .map(|(id, _installation, commit, maker)| {
            if !valid_app_id(&id) {
                return None;
            }
            if commit.is_empty() && maker.is_empty() {
                return Some((id, None));
            }
            let maker = (!maker.is_empty()).then_some(maker);
            valid_checksum(&commit).then_some((id, Some(Build { commit, maker })))
        })
        .collect()
}

/// The installed apps as Library1 answers them now: a plain method call, no proxy (a proxy's
/// property cache could ask `GetAll`, which the allow-list does not hold).
pub fn app_list(connection: Connection) -> AppList {
    AppList::new(move || {
        let connection = connection.clone();
        async move {
            let reply = connection
                .call_method(
                    Some(LIBRARY_NAME),
                    LIBRARY_PATH,
                    Some(LIBRARY_NAME),
                    "InstalledApps",
                    &(),
                )
                .await
                .ok()?;
            let (status, rows): (String, Vec<Row>) = reply.body().deserialize().ok()?;
            apps_of(&status, rows)
        }
    })
}

/// What says that the installed apps may have changed: InstalledAppsChanged, and Library1's name
/// changing its owner.
async fn changes(
    connection: &Connection,
) -> zbus::Result<impl futures_lite::Stream<Item = zbus::Result<Message>> + Unpin> {
    let changed = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(LIBRARY_NAME)?
        .path(LIBRARY_PATH)?
        .interface(LIBRARY_NAME)?
        .member("InstalledAppsChanged")?
        .build();
    let owner = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender("org.freedesktop.DBus")?
        .member("NameOwnerChanged")?
        .arg(0, LIBRARY_NAME)?
        .build();
    let changed = MessageStream::for_match_rule(changed, connection, None).await?;
    let owner = MessageStream::for_match_rule(owner, connection, None).await?;
    Ok(changed.or(owner))
}

/// Keeps the stored choices in line with the installed apps for as long as the bus is up: at start,
/// on each change and when Library1's name comes back, `AppList::read`.
pub async fn follow_library(connection: Connection, core: Shared, apps: Arc<AppList>) {
    let read = || async {
        let whole = apps.read(&core).await;
        whole
            .then_some(())
            .ok_or_else(|| zbus::Error::Failure("no complete list of the installed apps".into()))
    };
    ruya_profiles_client::follow_answers(
        "ruya-platform",
        "Library1",
        RETRY,
        true,
        changes(&connection).await,
        read,
        |()| async {},
    )
    .await;
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row(id: &str, commit: &str, maker: &str) -> Row {
        (id.into(), "system".into(), commit.into(), maker.into())
    }

    /// Half a list would read as removed apps, and their choices would go.
    #[test]
    fn a_list_is_taken_whole_or_not_at_all() {
        let commit = "a1".repeat(32);
        let good = row("org.example.Racer", &commit, "remote:flathub");
        let nobodys = row("org.example.Chess", &commit, "");
        let half = row("org.example.Half", "", "");
        let apps = apps_of("ok", vec![good.clone(), nobodys, half]).expect("a list");
        let build = |maker: Option<&str>| {
            Some(Build {
                commit: commit.clone(),
                maker: maker.map(str::to_owned),
            })
        };
        assert_eq!(apps["org.example.Racer"], build(Some("remote:flathub")));
        assert_eq!(apps["org.example.Chess"], build(None));
        assert_eq!(apps["org.example.Half"], None, "cannot be told");
        assert_eq!(
            apps_of("ok", Vec::new()),
            Some(Apps::new()),
            "none installed"
        );
        assert_eq!(apps_of("failed", Vec::new()), None);
        assert_eq!(apps_of("failed", vec![good.clone()]), None);
        for bad in [
            row("racer", &commit, ""),
            row("org.example.Chess", "a1b2", ""),
            row("org.example.Chess", "", "remote:flathub"),
        ] {
            assert_eq!(apps_of("ok", vec![good.clone(), bad]), None);
        }
    }
}
