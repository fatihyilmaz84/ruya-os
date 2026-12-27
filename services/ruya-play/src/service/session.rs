//! The running-app guard's view of `org.ruyaos.Session1` (05 §11, RUY-1265): `ListRunning`, the
//! one place that knows which app instances run, in every profile, `starting` and `stopping` and
//! frozen ones included. The service runs as root, which Session1's bus policy lets call it. The
//! call is made on the job runner's thread (`futures_lite::future::block_on`), never on the D-Bus
//! executor, over a connection of its own per job: one call per guarded job, whatever the number of
//! apps installed or running. The start-up re-commit (RUY-1286) asks the same, once per app it is
//! about to commit, on its own thread.

use crate::core::deps::{RunningApp, RunningApps};
use std::collections::HashMap;
use std::time::Duration;
use zbus::{OwnedVariant, Variant};

/// Session1's name, object and interface (`api/dbus/org.ruyaos.Session1.xml`).
const SESSION: &str = "org.ruyaos.Session1";
const PATH: &str = "/org/ruyaos/Session1";
/// How long the guard waits for the answer before it fails closed.
const TIMEOUT: Duration = Duration::from_secs(10);

/// `Session1.ListRunning`'s records, as the guard reads them: each must carry `instance` and
/// `app_id` as strings (other keys are ignored, as the contract asks). A record without them is a
/// malformed answer, so the whole answer is refused: the guard never reads "not running" from an
/// answer it could not read.
pub fn parse_running(records: &[HashMap<String, OwnedVariant>]) -> Result<Vec<RunningApp>, String> {
    let text =
        |record: &HashMap<String, OwnedVariant>, key: &str| match record.get(key).map(|v| &**v) {
            Some(Variant::Str(s)) => Ok(s.to_string()),
            _ => Err(format!("a ListRunning record has no string {key}")),
        };
    records
        .iter()
        .map(|r| {
            Ok(RunningApp {
                instance: text(r, "instance")?,
                app_id: text(r, "app_id")?,
            })
        })
        .collect()
}

/// `RunningApps` over the system bus.
#[derive(Debug, Default, Clone, Copy)]
pub struct Session1Running;

impl Session1Running {
    async fn list_running() -> Result<Vec<HashMap<String, OwnedVariant>>, zbus::Error> {
        let conn = zbus::connection::Builder::system()
            .method_timeout(TIMEOUT)
            .build()
            .await?;
        let reply = conn
            .call_method(Some(SESSION), PATH, Some(SESSION), "ListRunning", &())
            .await?;
        reply.body().deserialize()
    }
}

impl RunningApps for Session1Running {
    fn list(&self) -> Result<Vec<RunningApp>, String> {
        let records = futures_lite::future::block_on(Self::list_running())
            .map_err(|e| format!("Session1.ListRunning: {e}"))?;
        parse_running(&records)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn record(pairs: &[(&str, Variant<'_>)]) -> HashMap<String, OwnedVariant> {
        pairs
            .iter()
            .map(|(k, v)| (k.to_string(), OwnedVariant::try_from(v.clone()).unwrap()))
            .collect()
    }

    #[test]
    fn every_record_is_read_whatever_its_state_profile_or_freeze() {
        let records = vec![
            record(&[
                ("instance", Variant::from("ruya-app-p1-play.a.b.c.service")),
                ("app_id", Variant::from("play.a.b.c")),
                ("profile", Variant::from("p1")),
                ("state", Variant::from("starting")),
                ("frozen", Variant::from(false)),
            ]),
            record(&[
                ("instance", Variant::from("i2")),
                ("app_id", Variant::from("play.d.e.f")),
                ("profile", Variant::from("p2")),
                ("state", Variant::from("stopping")),
                ("frozen", Variant::from(true)),
                ("started", Variant::from(7i64)),
                ("some_later_key", Variant::from(1u32)),
            ]),
        ];
        let apps = parse_running(&records).unwrap();
        assert_eq!(
            apps.iter().map(|a| a.app_id.as_str()).collect::<Vec<_>>(),
            ["play.a.b.c", "play.d.e.f"]
        );
        assert_eq!(apps[0].instance, "ruya-app-p1-play.a.b.c.service");
        assert_eq!(parse_running(&[]).unwrap(), Vec::new());
    }

    #[test]
    fn a_malformed_record_refuses_the_whole_answer() {
        let good = record(&[
            ("instance", Variant::from("i")),
            ("app_id", Variant::from("play.a.b.c")),
        ]);
        for bad in [
            record(&[("instance", Variant::from("i"))]),
            record(&[("app_id", Variant::from("play.x.y.z"))]),
            record(&[
                ("instance", Variant::from("i")),
                ("app_id", Variant::from(3u32)),
            ]),
        ] {
            assert!(parse_running(&[good.clone(), bad]).is_err());
        }
    }
}
