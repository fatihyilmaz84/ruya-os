//! ruya-platform-mock: the Platform API on a developer's session bus (RUY-158; never in the image).
//! It serves the service's own `org.ruyaos.Platform1` objects (Lifecycle, Players, and Manage unchecked as
//! in `--session`) over the service's core, with who a caller is taken from a scenario file
//! (`ruya_platform::mock`), plus the control interface `org.ruyaos.Platform1Mock`. Linux only: it
//! reads the caller's environment from `/proc`. A bus that passes no pidfd of the caller
//! (`ProcessFD` in `GetConnectionCredentials`; Ubuntu 24.04's dbus-daemon) will do: the mock opens
//! one itself from the caller's pid, which the console's service never does (RUY-2460).
//! At start it lists the scenario's ROM entries, each with its id and its primary SHA-1.
//!
//!     ruya-platform-mock --scenario <file> [--state <dir>]    serve (until killed)
//!     ruya-platform-mock wait [<seconds>]                      wait until a mock serves (default 10)
//!     ruya-platform-mock fire <event> [<value_ms>] [--app <name>]
//!     ruya-platform-mock launch <app> <rom-id>                 "" for no ROM; not `ok`: exit 1
//!     ruya-platform-mock switch-profile <profile-id>
//!     ruya-platform-mock fault <Register|SaveDone> [<status>]  no status: the real answer again
//!     ruya-platform-mock answer <always|once|deny|cancel> [<entry-id>...] [--app <app-id>] [--wait <seconds>]
//!         the player's answer to the one ROM request waiting (of that app), waiting for it
//!         (default 10 s): Manage.ListAccessRequests, then Manage.AnswerAccess (RUY-1307)
//!     ruya-platform-mock remove-entry <entry-id>               the entry leaves the collection
//!     ruya-platform-mock deliver-cover <entry-id> [<text>]     a new box art cover, a new token
//!         (of the bytes of <text> when given, else the scenario's picture)
//!     ruya-platform-mock join <slot> <profile-id>              a player sits down in seat 2 to 4
//!     ruya-platform-mock leave <slot>                          and leaves it
//!     ruya-platform-mock away <slot> <on|off>                  the seat's controller goes, or is back
//!     ruya-platform-mock input <on|off>                        off: the controllers' service is silent
//!
//! `fire`, `switch-profile`, `fault`, `answer`, `remove-entry`, `deliver-cover` and the four of the players print the answer
//! and exit 0 once the mock answered; `launch` prints it too, and exits 1 when it is not `ok`.

use std::error::Error;
use std::time::{Duration, Instant};

use std::collections::HashMap;

use ruya_platform::dbus::{BUS_NAME, OBJECT_PATH};
use ruya_platform::mock::{MOCK_BUS_NAME, MOCK_PATH};
use zbus::fdo::DBusProxy;
use zbus::names::BusName;
use zbus::Connection;

const MOCK_INTERFACE: &str = "org.ruyaos.Platform1Mock";
const USAGE: &str = "usage: ruya-platform-mock --scenario <file> [--state <dir>]
       ruya-platform-mock wait [<seconds>]
       ruya-platform-mock fire <background|resume|stopping> [<value_ms>] [--app <name>]
       ruya-platform-mock launch <app> <rom-id>
       ruya-platform-mock switch-profile <profile-id>
       ruya-platform-mock fault <Register|SaveDone> [<status>]
       ruya-platform-mock answer <always|once|deny|cancel> [<entry-id>...] [--app <app-id>] [--wait <seconds>]
       ruya-platform-mock remove-entry <entry-id>
       ruya-platform-mock deliver-cover <entry-id> [<text>]
       ruya-platform-mock join <slot> <profile-id>
       ruya-platform-mock leave <slot>
       ruya-platform-mock away <slot> <on|off>
       ruya-platform-mock input <on|off>";
const MANAGE_INTERFACE: &str = "org.ruyaos.Platform1.Manage";

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let result = match args.first().map(String::as_str) {
        Some("wait") => wait(&args[1..]),
        Some("fire") => fire(&args[1..]),
        Some("launch") => launch(&args[1..]),
        Some("switch-profile") if args.len() == 2 => control("SwitchProfile", (args[1].as_str(),)),
        Some("fault") if (2..=3).contains(&args.len()) => control(
            "Fault",
            (args[1].as_str(), args.get(2).map_or("", String::as_str)),
        ),
        Some("answer") => answer(&args[1..]),
        Some("remove-entry") if args.len() == 2 => control("RemoveEntry", (args[1].as_str(),)),
        Some("deliver-cover") if (2..=3).contains(&args.len()) => control(
            "DeliverCover",
            (args[1].as_str(), args.get(2).map_or("", String::as_str)),
        ),
        Some(command @ ("join" | "leave" | "away" | "input")) => seats(command, &args[1..]),
        Some("--help") | Some("-h") => {
            println!("{USAGE}");
            Ok(())
        }
        Some(a) if a.starts_with("--") => serve::run(&args),
        _ => Err(USAGE.into()),
    };
    if let Err(err) = result {
        eprintln!("ruya-platform-mock: {err}");
        std::process::exit(1);
    }
}

/// The players at the mock's seats (RUY-2362).
fn seats(command: &str, args: &[String]) -> Result<(), Box<dyn Error>> {
    let words: Vec<&str> = args.iter().map(String::as_str).collect();
    let slot = || {
        words
            .first()
            .and_then(|s| s.parse::<u32>().ok())
            .ok_or(USAGE)
    };
    let is_on = |word: &str| match word {
        "on" => Ok(true),
        "off" => Ok(false),
        _ => Err(USAGE),
    };
    match (command, words.as_slice()) {
        ("join", [_, profile]) => control("JoinPlayer", (slot()?, *profile)),
        ("leave", [_]) => control("LeavePlayer", (slot()?,)),
        ("away", [_, away]) => control("SetAway", (slot()?, is_on(away)?)),
        ("input", [on]) => control("StopInput", (!is_on(on)?,)),
        _ => Err(USAGE.into()),
    }
}

/// Whether a mock serves on the session bus.
async fn mock_runs(conn: &Connection) -> Result<bool, Box<dyn Error>> {
    let name = BusName::try_from(MOCK_BUS_NAME)?;
    Ok(DBusProxy::new(conn).await?.name_has_owner(name).await?)
}

fn not_running() -> Box<dyn Error> {
    format!(
        "no Platform mock on the session bus ({MOCK_BUS_NAME} has no owner): start \
         `ruya-platform-mock --scenario <file>` first"
    )
    .into()
}

fn wait(args: &[String]) -> Result<(), Box<dyn Error>> {
    let secs: u64 = match args {
        [] => 10,
        [s] => s.parse().map_err(|_| USAGE)?,
        _ => return Err(USAGE.into()),
    };
    futures_lite::future::block_on(async {
        let conn = Connection::session().await?;
        let until = Instant::now() + Duration::from_secs(secs);
        while !mock_runs(&conn).await? {
            if Instant::now() >= until {
                return Err(format!("{MOCK_BUS_NAME} did not appear within {secs} s").into());
            }
            async_io::Timer::after(Duration::from_millis(50)).await;
        }
        Ok(())
    })
}

fn fire(args: &[String]) -> Result<(), Box<dyn Error>> {
    let mut app = String::new();
    let mut rest = Vec::new();
    let mut it = args.iter();
    while let Some(a) = it.next() {
        if a == "--app" {
            app = it.next().ok_or(USAGE)?.clone();
        } else {
            rest.push(a.as_str());
        }
    }
    let (event, value_ms) = match rest.as_slice() {
        [event] => (*event, 0),
        [event, ms] => (*event, ms.parse::<u64>().map_err(|_| USAGE)?),
        _ => return Err(USAGE.into()),
    };
    control("Fire", (app.as_str(), event, value_ms))
}

/// The console starting the scenario app `<app>` with the ROM entry `<rom-id>` ("" for none): the
/// control interface's `Launch` (RUY-1646), so a test needs no busctl. For the app's current run, as
/// `Fire` is. Prints the answer, and fails when it is not `ok`.
fn launch(args: &[String]) -> Result<(), Box<dyn Error>> {
    let (app, rom_id) = launch_args(args)?;
    let status = control_status("Launch", (app, rom_id))?;
    println!("{status}");
    if status != "ok" {
        return Err(format!("Launch {app} {rom_id:?} answered {status:?}, not \"ok\"").into());
    }
    Ok(())
}

/// `<app> <rom-id>`: both given, the ROM id may be empty.
fn launch_args(args: &[String]) -> Result<(&str, &str), Box<dyn Error>> {
    match args {
        [app, rom_id] => Ok((app.as_str(), rom_id.as_str())),
        _ => Err(USAGE.into()),
    }
}

/// The player's answer to a waiting ROM request, without a shell (sample tests, RUY-1307): Manage
/// as the shell calls it (the mock's Manage is unchecked). The one request waiting, of `--app`
/// when given; several waiting is an error that names their apps.
fn answer(args: &[String]) -> Result<(), Box<dyn Error>> {
    let (mut app, mut secs, mut rest) = (None, 10u64, Vec::new());
    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "--app" => app = Some(it.next().ok_or(USAGE)?.clone()),
            "--wait" => secs = it.next().ok_or(USAGE)?.parse().map_err(|_| USAGE)?,
            _ => rest.push(a.as_str()),
        }
    }
    let Some((choice, ids)) = rest.split_first() else {
        return Err(USAGE.into());
    };
    futures_lite::future::block_on(async {
        let conn = Connection::session().await?;
        if !mock_runs(&conn).await? {
            return Err(not_running());
        }
        let until = Instant::now() + Duration::from_secs(secs);
        let request = loop {
            let reply = conn
                .call_method(
                    Some(BUS_NAME),
                    OBJECT_PATH,
                    Some(MANAGE_INTERFACE),
                    "ListAccessRequests",
                    &(),
                )
                .await?;
            let (status, list): (String, Vec<HashMap<String, zbus::OwnedVariant>>) =
                reply.body().deserialize()?;
            if status != "ok" {
                return Err(format!("ListAccessRequests: {status}").into());
            }
            let text = |r: &HashMap<String, zbus::OwnedVariant>, k: &str| {
                r.get(k)
                    .and_then(|v| <&str>::try_from(&**v).ok())
                    .unwrap_or_default()
                    .to_owned()
            };
            let waiting: Vec<(String, String)> = list
                .iter()
                .map(|r| (text(r, "request"), text(r, "app")))
                .filter(|(_, a)| app.as_ref().is_none_or(|want| want == a))
                .collect();
            match waiting.as_slice() {
                [(request, _)] => break request.clone(),
                [] if Instant::now() < until => {
                    async_io::Timer::after(Duration::from_millis(50)).await;
                }
                [] => return Err(format!("no ROM request waited within {secs} s").into()),
                several => {
                    let apps: Vec<&str> = several.iter().map(|(_, a)| a.as_str()).collect();
                    return Err(format!(
                        "{} requests wait ({}): name the app with --app",
                        several.len(),
                        apps.join(", ")
                    )
                    .into());
                }
            }
        };
        let reply = conn
            .call_method(
                Some(BUS_NAME),
                OBJECT_PATH,
                Some(MANAGE_INTERFACE),
                "AnswerAccess",
                &(request.as_str(), *choice, ids),
            )
            .await?;
        let status: String = reply.body().deserialize()?;
        println!("{status}");
        Ok(())
    })
}

/// Calls `member` of the control interface and prints its status.
fn control<B>(member: &str, body: B) -> Result<(), Box<dyn Error>>
where
    B: serde::Serialize + zbus::DynamicType,
{
    println!("{}", control_status(member, body)?);
    Ok(())
}

/// Calls `member` of the control interface and returns its status.
fn control_status<B>(member: &str, body: B) -> Result<String, Box<dyn Error>>
where
    B: serde::Serialize + zbus::DynamicType,
{
    futures_lite::future::block_on(async {
        let conn = Connection::session().await?;
        if !mock_runs(&conn).await? {
            return Err(not_running());
        }
        let reply = conn
            .call_method(
                Some(MOCK_BUS_NAME),
                MOCK_PATH,
                Some(MOCK_INTERFACE),
                member,
                &body,
            )
            .await?;
        Ok(reply.body().deserialize()?)
    })
}

#[cfg(target_os = "linux")]
mod serve {
    use std::error::Error;
    use std::path::PathBuf;
    use std::sync::Arc;
    use std::time::Duration;

    use async_executor::Executor;
    use ruya_platform::dbus::{watch_names, BUS_NAME, OBJECT_PATH};
    use ruya_platform::mock::{
        self, Instances, LinuxProcesses, MockGameData, Processes, Scenario, APP_ENV, MOCK_BUS_NAME,
        MOCK_PATH,
    };
    use ruya_platform::roms_dbus::watch_requests;
    use ruya_platform::roms_manage_dbus::follow_gamedata;
    use ruya_platform::saves_manage_dbus::follow_saves;
    use ruya_platform::store::Store;
    use zbus::fdo::DBusProxy;
    use zbus::names::BusName;

    pub fn run(args: &[String]) -> Result<(), Box<dyn Error>> {
        let (mut scenario_file, mut state) = (None, None);
        let mut it = args.iter();
        while let Some(a) = it.next() {
            match a.as_str() {
                "--scenario" => scenario_file = it.next().map(PathBuf::from),
                "--state" => state = it.next().map(PathBuf::from),
                _ => return Err(super::USAGE.into()),
            }
        }
        let scenario_file = scenario_file.ok_or(super::USAGE)?;
        let text = std::fs::read_to_string(&scenario_file)
            .map_err(|e| format!("{}: {e}", scenario_file.display()))?;
        let scenario = Arc::new(Instances::new(
            Scenario::parse(&text).map_err(|e| format!("{}: {e}", scenario_file.display()))?,
        ));
        // A member's `file` is relative to the scenario file's folder.
        let base = scenario_file
            .parent()
            .map(std::path::Path::to_path_buf)
            .unwrap_or_default();
        // Each run starts with no choices: every capability has its default. A folder the mock
        // made itself is removed when it ends (the bus closed, SIGTERM, SIGINT or an error); one
        // given with --state is the caller's.
        let own = state.is_none();
        let state = state.unwrap_or_else(|| {
            std::env::temp_dir().join(format!("ruya-platform-mock-{}", std::process::id()))
        });
        if own {
            // Before zbus starts its threads.
            let dir = state.clone();
            ruya_bus::stop::on_stop(move || {
                let _ = std::fs::remove_dir_all(&dir);
                std::process::exit(0);
            })?;
        }
        let result = serve(scenario, &state, &base);
        if own {
            let _ = std::fs::remove_dir_all(&state);
        }
        result
    }

    fn serve(
        scenario: Arc<Instances>,
        state: &std::path::Path,
        base: &std::path::Path,
    ) -> Result<(), Box<dyn Error>> {
        let store = Store::open(state)?;
        let core = mock::core(scenario.clone(), Box::new(LinuxProcesses), store)?;
        let gd = Arc::new(MockGameData::new(
            &state.join("roms"),
            &scenario.entries,
            base,
        )?);
        let after = Arc::new(Executor::new());
        let announced = gd.announced();
        let objects = mock::Objects::new(core.clone(), scenario.clone(), gd.clone(), after.clone());
        let opened = objects.opened;
        let saves_announced = objects.saves.announced();

        futures_lite::future::block_on(after.run(async {
            let connection = zbus::connection::Builder::session()
                .method_timeout(Duration::from_secs(10))
                .serve_at(OBJECT_PATH, objects.lifecycle)
                .serve_at(OBJECT_PATH, objects.manage)
                .serve_at(OBJECT_PATH, objects.players)
                .serve_at(OBJECT_PATH, objects.roms)
                .serve_at(OBJECT_PATH, objects.roms_manage)
                .serve_at(OBJECT_PATH, objects.saves_manage)
                .serve_at(MOCK_PATH, objects.control)
                .build()
                .await?;
            // The recipe needs the caller's pidfd: the bus's, or one the mock opens. With neither
            // every caller would be not-an-app, so say so now instead.
            let bus = DBusProxy::new(&connection).await?;
            let me = connection.unique_name().ok_or("no unique name")?.clone();
            let creds = bus
                .get_connection_credentials(BusName::try_from(me.as_str())?)
                .await?;
            if creds.process_fd().is_none() {
                let own = creds.process_id().filter(|pid| *pid == std::process::id());
                if own.and_then(|pid| LinuxProcesses.open_pidfd(pid)).is_none() {
                    return Err(
                        "this bus passes no ProcessFD and the mock cannot open a pidfd by the pid \
                         the bus gives, so no caller could be identified: run the bus and the mock \
                         in the same container, on Linux 5.3 or newer"
                            .into(),
                    );
                }
                eprintln!(
                    "ruya-platform-mock: this bus passes no ProcessFD: callers are found by their pid"
                );
            }
            let listing = gd.listing();
            if !listing.is_empty() {
                eprintln!("ruya-platform-mock: the ROM entries (id, primary SHA-1, system, title):");
                for line in listing {
                    eprintln!("  {line}");
                }
            }
            ruya_bus::take_name(&connection, BUS_NAME).await?;
            ruya_bus::take_name(&connection, MOCK_BUS_NAME).await?;
            let apps: Vec<String> = scenario
                .apps
                .iter()
                .map(|(name, app)| {
                    let default = scenario.default_app.as_deref() == Some(name.as_str());
                    format!(
                        "{name} = {} {}{}",
                        app.app_id,
                        app.instance,
                        if default { " (default)" } else { "" }
                    )
                })
                .collect();
            eprintln!(
                "ruya-platform-mock: serving {BUS_NAME} and {MOCK_BUS_NAME} on the session bus; \
                 every caller is profile {} (active {}); apps by {APP_ENV}: {}; permissions in {}",
                scenario.profile,
                scenario.active(),
                apps.join(", "),
                state.display()
            );
            futures_lite::future::zip(
                futures_lite::future::zip(
                    watch_names(connection.clone(), core.clone()),
                    // The door's one follower of GameData1, over the mock collection's
                    // announcements (RUY-1677).
                    follow_gamedata(connection.clone(), core.clone(), gd.clone(), announced),
                ),
                // And its one follower of Saves1, over the mock's saves (RUY-2208).
                futures_lite::future::zip(
                    follow_saves(connection.clone(), core.clone(), saves_announced),
                    futures_lite::future::zip(
                        ruya_platform::held::run(&core, &*gd),
                        watch_requests(
                            connection.clone(),
                            core.clone(),
                            gd.clone(),
                            after.clone(),
                            opened,
                        ),
                    ),
                ),
            )
            .await;
            Ok::<(), Box<dyn Error>>(())
        }))
    }
}

#[cfg(not(target_os = "linux"))]
mod serve {
    pub fn run(_args: &[String]) -> Result<(), Box<dyn std::error::Error>> {
        Err(
            "the mock serves on Linux only (it reads the caller's environment from /proc); its \
             control commands work anywhere"
                .into(),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::launch_args;

    fn args(a: &[&str]) -> Vec<String> {
        a.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn launch_takes_an_app_and_a_rom_id_and_the_id_may_be_empty() {
        assert_eq!(
            launch_args(&args(&["player", "00112233"])).unwrap(),
            ("player", "00112233")
        );
        assert_eq!(launch_args(&args(&["other", ""])).unwrap(), ("other", ""));
    }

    #[test]
    fn launch_refuses_any_other_number_of_arguments() {
        let bad_calls: [&[&str]; 3] = [&[], &["player"], &["player", "id", "more"]];
        for bad in bad_calls {
            let err = launch_args(&args(bad)).unwrap_err().to_string();
            assert!(
                err.contains("ruya-platform-mock launch <app> <rom-id>"),
                "{err}"
            );
        }
    }
}
