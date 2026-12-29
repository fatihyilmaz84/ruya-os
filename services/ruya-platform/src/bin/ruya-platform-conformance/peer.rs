//! An app for the runner: a child process (`ruya-platform-conformance peer`) that is one app of
//! the mock's scenario (`RUYA_MOCK_APP`), opens connections and calls Lifecycle and Roms on them
//! as the runner says on stdin, and reports every reply and every Lifecycle and Roms signal on
//! stdout:
//!
//!     open                      -> opened <n>
//!     call <n> <M>              -> reply <n> <status>  |  error <n> <D-Bus error name>
//!     request <n> <scope> <json> -> reply <n> <status> <request>   (RequestRomAccess; json: the
//!                                  args object, strings, booleans and string arrays)
//!     cancel <n> <request>      -> reply <n> <status>              (CancelRomAccess)
//!     list <n> <scope>          -> reply <n> <status> <ids>        (ListRoms, the first page)
//!     discs <n> <scope>         -> reply <n> <status> <id>:<discs>|...  (as list, each id with its
//!                                  record's `discs`, `?` when it has none of signature u)
//!     identified <n> <scope>    -> reply <n> <status> <id>:<b>|...  (as list, each id with its
//!                                  record's `identified`, `?` when it has none of signature b)
//!     available <n> <scope>     -> reply <n> <status> <id>:<b>|...  (as list, each id with its
//!                                  record's `available`, `?` when it has none of signature b)
//!     art-token <n> <scope>     -> reply <n> <status> <id>:<art>|...  (as list, each id with its
//!                                  record's `art`, `-` for "", `?` when it has none of signature s;
//!                                  RUY-1796)
//!     open-rom <n> <id> [<max>] -> reply <n> <status> <names>      (OpenRom with max_fds <max>, else
//!                                  128, which zbus takes; every fd must be a
//!                                  regular file opened read-only, else error <n> not-read-only,
//!                                  that does not reopen for writing through /proc/self/fd, else
//!                                  error <n> reopens-for-writing; [`write_reopen_checked`])
//!     open-rom-keep <n> <id>    -> as open-rom, and the fds are kept, by id (RUY-1307)
//!     read-kept <n> <id>        -> reply <n> ok <sha1s>  |  error <n> not-kept   (each kept fd
//!                                  read from its start: the SHA-1 of its bytes)
//!     art <n> <ids>             -> reply <n> <status> <id>:<token>:<sha1>|...  (OpenRomArt; ids:
//!                                  joined with `,`, `-` for none; each record's token and the
//!                                  SHA-1 of its fd's bytes, each fd checked as open-rom's;
//!                                  RUY-1798, RUY-2140)
//!     art-keep <n> <ids>        -> as art, and each fd is kept as `art:<id>` (read-kept <n> art:<id>)
//!     art-both <n> <m> <ids> <id> -> reply <n> <status> <status>|<status>  (OpenRomArt on the
//!                                  connections n and m at the same time, the two statuses with
//!                                  "ok" first, and that of an OpenRom of <id> on n meanwhile)
//!     close <n>                 -> closed <n>
//!     (any time)                   signal <n> <Member> [<arguments>] unicast|broadcast
//!
//! The manager door (RomsManage, RUY-1390; `<json>` as for `request`, one word, last):
//!
//!     entries <n> <json>        -> reply <n> <status> <ids>        (ListEntries(filter, 0, 500))
//!     entries-art <n> <json>    -> reply <n> <status> <id>:<art>|...  (as entries, each id with its
//!                                  record's `art` as for art-token; RUY-1796)
//!     systems <n>               -> reply <n> <status> <id>:<entries>|...  (ListSystems, the
//!                                  systems with entries only)
//!     candidates <n> <id> <q>   -> reply <n> <status> <matches>    (Candidates; `-` is "")
//!     fix <n> <id> <json>       -> reply <n> <status>              (FixMatch)
//!     set-system <n> <system> <ids> -> reply <n> <status> <id:reason:twin words>  (SetSystem;
//!                                  `-` for no twin)
//!     delete <n> <json>         -> reply <n> <status> <request>    (Delete; json: the ids array)
//!     import <n> <json>         -> reply <n> <status> <request>    (StartImport)
//!     play <n> <id>             -> reply <n> <status> <request>    (Play)
//!     has-app <n> <id>          -> reply <n> <status> <b>          (HasApp; RUY-1817)
//!     default-app <n> <system>  -> reply <n> <status> <chosen>:<installed>:<name>  (DefaultApp)
//!     choose-app <n> <system>   -> reply <n> <status> <request>    (ChooseDefaultApp)
//!     locations <n>             -> reply <n> <status> <ids>        (ListLocations)
//!     settings <n>              -> reply <n> <status> artwork:<b>  (GetSettings; `?` absent)
//!     set <n> <key> <json>      -> reply <n> <status>              (SetSetting; json: one value)
//!     jobs <n>                  -> reply <n> <status> <id>:<state>:<mine>|...  (ListJobs)
//!     cancel-job <n> <job>      -> reply <n> <status>              (CancelJob)
//!     import-available <n>      -> reply <n> <status> <b>          (ImportAvailable)
//!     manage-art <n> <ids>      -> reply <n> <status> <id>:<token>:<sha1>|...  (OpenArt, as art;
//!                                  RUY-1834)
//!     delete-artwork <n>        -> reply <n> <status>              (DeleteArtwork)
//!     move <n> <location> <json> -> reply <n> <status> <request>   (Move; json: the filter)
//!     add-location <n> <json>   -> reply <n> <status> <request>    (AddLocation; json: its args)
//!     remove-location <n> <location> -> reply <n> <status> <request>  (RemoveLocation)
//!
//! The saves door (SavesManage, RUY-2208; every record is checked for a path first: one is an error):
//!
//!     saves <n> <offset> <limit>         -> reply <n> <status> <total> <ids> <app>:<name>:<full>|...
//!                                  (ListGames; a name's spaces as `_`, `-` for none; one more word, `reading`,
//!                                  while the saves are not known)
//!     slots <n> <game> <offset> <limit>  -> reply <n> <status> <total> <kind>.<slot>[:damaged]|...
//!     versions <n> <game> <offset> <limit> -> reply <n> <status> <total> <id>:<reason>:<kept>:<slots>|...
//!                                  (ListVersions; the number of its slots, `-` when they are not listed)
//!     damaged <n> <app> <offset> <limit> -> as versions            (ListDamaged)
//!     saves-jobs <n>            -> reply <n> <status> <id>:<kind>:<state>:<status>:<reason>|...
//!     keep <n> <game>           -> reply <n> <status> <job>        (Keep)
//!     set-kept <n> <version> <true|false> -> reply <n> <status> <job>  (SetKept)
//!
//! Who is playing (Players, RUY-2362; a record that is not exactly the contract's keys, says that somebody
//! shares who they are or names a profile of the scenario is an error):
//!
//!     players <n>               -> reply <n> <status> <slot>:<away>:<rrggbb>:<name>|...  (GetPlayers; a name's
//!                                  spaces as `_`)
//!
//! A list of ids or names is joined with `|`, `-` when empty. [`Peer`] is the runner's side.

use ruya_bus::call::error_name;
use std::collections::{HashMap, VecDeque};
use std::io::{BufRead, BufReader, Write};
use std::process::{Child, ChildStdin, Command, ExitCode, Stdio};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use std::collections::HashMap as Map;

use futures_lite::StreamExt;
use ruya_jobs::record::ROM_MOVE;
use ruya_platform::dbus::{BUS_NAME, OBJECT_PATH};
use ruya_platform::lifecycle::INTERFACE;
use ruya_platform::mock::APP_ENV;
use ruya_platform::players::{INTERFACE as PLAYERS, PLAYER_KEYS};
use ruya_platform::roms::INTERFACE as ROMS;
use ruya_platform::roms_manage::INTERFACE as ROMS_MANAGE;
use ruya_platform::saves_manage::INTERFACE as SAVES_MANAGE;
use zbus::{Connection, MatchRule, MessageStream};
use zbus::{OwnedVariant, Variant};

/// The peer's commands that call Roms.
const ROMS_COMMANDS: &[&str] = &[
    "request",
    "cancel",
    "list",
    "discs",
    "identified",
    "available",
    "header",
    "art-token",
    "art",
];

/// The ROM door's art member (`art`, `art-keep`); the manager door's is RomsManage `OpenArt`.
const ROM_ART: (&str, &str) = (ROMS, "OpenRomArt");

/// The peer's commands that call RomsManage, each with its number of words (a JSON argument is
/// the last word and kept whole).
const MANAGE_COMMANDS: &[(&str, usize)] = &[
    ("entries", 3),
    ("entries-art", 3),
    ("systems", 2),
    ("candidates", 4),
    ("fix", 4),
    ("set-system", 4),
    ("delete", 3),
    ("import", 3),
    ("play", 3),
    ("has-app", 3),
    ("default-app", 3),
    ("choose-app", 3),
    ("locations", 2),
    ("settings", 2),
    ("set", 4),
    ("jobs", 2),
    ("cancel-job", 3),
    ("import-available", 2),
    ("manage-art", 3),
    ("delete-artwork", 2),
    ("move", 4),
    ("add-location", 3),
    ("remove-location", 3),
];

/// The peer's commands that call SavesManage.
const SAVES_COMMANDS: &[&str] = &[
    "saves",
    "slots",
    "versions",
    "damaged",
    "saves-jobs",
    "keep",
    "set-kept",
];

/// The `max_fds` of an `OpenRom` that names none: zbus has no limit of its own (ADR-048 A34).
const MAX_FDS: u32 = ruya_ids::MAX_ENTRY_MEMBERS as u32;

/// The fds an `open-rom-keep` kept, by entry id: (member name, file); an `art-keep`'s by
/// `art:<id>`, its one fd named by its token.
type Kept = HashMap<String, Vec<(String, std::fs::File)>>;

/// Whether a received fd's reopen for writing is checked: not as root, which passes any file mode
/// (the mock's files are 0444; on a console the fd carries GameData1's read-only view, which
/// `vm-platform-check.sh roms` checks, and an app never runs as root).
#[cfg(target_os = "linux")]
pub fn write_reopen_checked() -> bool {
    // SAFETY: geteuid has no arguments and cannot fail.
    unsafe { libc::geteuid() != 0 }
}

#[cfg(not(target_os = "linux"))]
pub fn write_reopen_checked() -> bool {
    false
}

/// How long the runner waits for a reply or a signal it expects.
pub const PATIENCE: Duration = Duration::from_secs(10);

type Out = Arc<Mutex<std::io::Stdout>>;

fn say(out: &Out, line: &str) {
    if let Ok(mut o) = out.lock() {
        let _ = writeln!(o, "{line}");
        let _ = o.flush();
    }
}

/// A list on one line: joined with `|`, `-` when empty.
pub fn joined(items: &[String]) -> String {
    if items.is_empty() {
        "-".to_owned()
    } else {
        items.join("|")
    }
}

/// The signal of `msg` as a line, `None` for anything else.
fn signal_line(n: usize, msg: &zbus::Message, me: &str) -> Option<String> {
    let header = msg.header();
    let interface = header.interface().map(|i| i.as_str().to_owned());
    if header.message_type() != zbus::message::Type::Signal
        || !matches!(interface.as_deref(), Some(i) if [INTERFACE, PLAYERS, ROMS, ROMS_MANAGE, SAVES_MANAGE].contains(&i))
    {
        return None;
    }
    let member = header.member()?.as_str().to_owned();
    let arg = match member.as_str() {
        "Resume" => format!(" {}", msg.body().deserialize::<u64>().ok()?),
        "Stopping" => format!(" {}", msg.body().deserialize::<u32>().ok()?),
        "RomAccessResponse" => {
            let (request, status, roms) = msg
                .body()
                .deserialize::<(String, String, Vec<String>)>()
                .ok()?;
            format!(" {request} {status} {}", joined(&roms))
        }
        // RomsManage (RUY-1390).
        "ManageResponse" => {
            let (request, status, job) =
                msg.body().deserialize::<(String, String, String)>().ok()?;
            format!(" {request} {status} {}", dash(&job))
        }
        "EntriesChanged" => {
            let (added, removed, changed) = msg
                .body()
                .deserialize::<(Vec<String>, Vec<String>, Vec<String>)>()
                .ok()?;
            format!(
                " {} {} {}",
                joined(&added),
                joined(&removed),
                joined(&changed)
            )
        }
        "JobChanged" if interface.as_deref() == Some(SAVES_MANAGE) => {
            let job = msg.body().deserialize::<Map<String, OwnedVariant>>().ok()?;
            format!(" {}", saves_job_words(&job))
        }
        "GamesChanged" => format!(
            " {}",
            joined(&msg.body().deserialize::<Vec<String>>().ok()?)
        ),
        "JobChanged" => {
            let job = msg.body().deserialize::<Map<String, OwnedVariant>>().ok()?;
            format!(" {}", job_words(&job))
        }
        "ImportAvailableChanged" => format!(" {}", msg.body().deserialize::<bool>().ok()?),
        _ => String::new(),
    };
    let to = match header.destination() {
        Some(d) if d.as_str() == me => "unicast",
        Some(_) => "to-another",
        None => "broadcast",
    };
    Some(format!("signal {n} {member}{arg} {to}"))
}

async fn open(n: usize, out: Out) -> zbus::Result<Connection> {
    let conn = Connection::session().await?;
    let me = conn
        .unique_name()
        .map(|u| u.as_str().to_owned())
        .unwrap_or_default();
    // Every signal of the door's object: `signal_line` keeps those of its public interfaces.
    let rule = MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .sender(BUS_NAME)
        .path(OBJECT_PATH)
        .build()?;
    let mut stream = MessageStream::for_match_rule(rule, &conn, None).await?;
    std::thread::spawn(move || {
        futures_lite::future::block_on(async {
            while let Some(Ok(msg)) = stream.next().await {
                if let Some(line) = signal_line(n, &msg, &me) {
                    say(&out, &line);
                }
            }
        })
    });
    Ok(conn)
}

/// `error <name>` of a call that was refused, `error <why>` of one that failed otherwise.
fn failed(err: &zbus::Error) -> String {
    match error_name(err) {
        Some(name) => format!("error {}", name.as_str()),
        None => format!("error {err}"),
    }
}

async fn call(conn: &Connection, member: &str) -> String {
    let reply = conn
        .call_method(Some(BUS_NAME), OBJECT_PATH, Some(INTERFACE), member, &())
        .await;
    match reply {
        Ok(msg) => match msg.body().deserialize::<String>() {
            Ok(status) => format!("reply {status}"),
            Err(err) => format!("error not-a-status:{err}"),
        },
        Err(err) => failed(&err),
    }
}

/// A call of `interface` (Roms or RomsManage) and its reply as `reply <words>`, or
/// `error <name>`; `read` turns the body into words.
async fn door_call<B>(
    conn: &Connection,
    interface: &str,
    member: &str,
    body: &B,
    read: impl FnOnce(&zbus::Message) -> Result<String, String>,
) -> String
where
    B: serde::Serialize + zbus::DynamicType,
{
    match conn
        .call_method(Some(BUS_NAME), OBJECT_PATH, Some(interface), member, body)
        .await
    {
        Ok(msg) => match read(&msg) {
            Ok(words) => format!("reply {words}"),
            Err(err) => format!("error {err}"),
        },
        Err(err) => failed(&err),
    }
}

/// RequestRomAccess' args from a JSON object: strings, booleans and string arrays.
pub fn args_of(json: &str) -> Result<Map<String, Variant<'static>>, String> {
    let object: serde_json::Map<String, serde_json::Value> =
        serde_json::from_str(json).map_err(|e| format!("bad-args:{e}"))?;
    object
        .into_iter()
        .map(|(key, value)| {
            let value = match value {
                serde_json::Value::String(s) => Variant::from(s),
                serde_json::Value::Bool(b) => Variant::from(b),
                serde_json::Value::Array(items) => Variant::from(
                    items
                        .into_iter()
                        .map(|i| i.as_str().map(str::to_owned).ok_or("bad-args:not-strings"))
                        .collect::<Result<Vec<String>, _>>()?,
                ),
                _ => return Err("bad-args:type".to_owned()),
            };
            Ok((key, value))
        })
        .collect()
}

fn body<T: serde::de::DeserializeOwned + zbus::Type>(msg: &zbus::Message) -> Result<T, String> {
    msg.body()
        .deserialize::<T>()
        .map_err(|e| format!("not-its-shape:{e}"))
}

/// The received fd `fd` (named `name` in an error) as a file, once checked to be a regular file
/// opened read-only that does not reopen for writing through `/proc/self/fd` (ADR-048 A4,
/// RUY-1307).
#[cfg(target_os = "linux")]
fn checked_file(name: &str, fd: &zbus::OwnedFd) -> Result<std::fs::File, String> {
    use std::os::fd::{AsFd, AsRawFd};
    let owned = fd
        .as_fd()
        .try_clone_to_owned()
        .map_err(|e| format!("bad-fd:{e}"))?;
    // SAFETY: F_GETFL only reads the flags of an fd this function owns.
    let flags = unsafe { libc::fcntl(owned.as_raw_fd(), libc::F_GETFL) };
    let read_only = flags >= 0 && flags & libc::O_ACCMODE == libc::O_RDONLY;
    let file = std::fs::File::from(owned);
    let regular = file.metadata().map(|m| m.is_file()).unwrap_or(false);
    if !regular || !read_only {
        return Err(format!("not-read-only:{name}"));
    }
    let path = format!("/proc/self/fd/{}", file.as_raw_fd());
    if write_reopen_checked()
        && std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(&path)
            .is_ok()
    {
        return Err(format!("reopens-for-writing:{name}"));
    }
    Ok(file)
}

/// OpenRom's status and members, each fd a [`checked_file`].
#[cfg(target_os = "linux")]
fn members_of(msg: &zbus::Message) -> Result<(String, Vec<(String, std::fs::File)>), String> {
    let (status, members): (String, Vec<(String, zbus::OwnedFd)>) = body(msg)?;
    let mut files = Vec::with_capacity(members.len());
    for (name, fd) in &members {
        files.push((name.clone(), checked_file(name, fd)?));
    }
    Ok((status, files))
}

#[cfg(not(target_os = "linux"))]
fn members_of(_msg: &zbus::Message) -> Result<(String, Vec<(String, std::fs::File)>), String> {
    Err("no-fds-off-linux".to_owned())
}

/// An art call's status and its records: (entry id, token, its fd as a [`checked_file`]).
type Art = (String, Vec<(String, String, std::fs::File)>);

#[cfg(target_os = "linux")]
fn art_of(msg: &zbus::Message) -> Result<Art, String> {
    let (status, art): (String, Vec<(String, String, zbus::OwnedFd)>) = body(msg)?;
    let mut records = Vec::with_capacity(art.len());
    for (id, token, fd) in &art {
        records.push((id.clone(), token.clone(), checked_file("art", fd)?));
    }
    Ok((status, records))
}

#[cfg(not(target_os = "linux"))]
fn art_of(_msg: &zbus::Message) -> Result<Art, String> {
    Err("no-fds-off-linux".to_owned())
}

/// `OpenRomArt(ids)`, or the manager door's `OpenArt(ids)` (`interface`, `member`; `ids` as the
/// command has them): `reply <status> <id>:<token>:<sha1>|...`, the SHA-1 of each fd's bytes read
/// from its start, or `error <why>`; with `keep`, each fd goes into `kept` as `art:<id>`.
async fn open_art(
    conn: &Connection,
    (interface, member): (&str, &str),
    ids: &str,
    mut keep: Option<&mut Kept>,
) -> String {
    door_call(conn, interface, member, &(ids_of(ids),), |msg| {
        let (status, records) = art_of(msg)?;
        let mut words = Vec::with_capacity(records.len());
        for (id, token, file) in records {
            let mut files = [(token.clone(), file)];
            let sha1s = sha1s_from_start(&mut files)?;
            words.push(format!("{id}:{token}:{}", sha1s.concat()));
            if let Some(kept) = keep.as_deref_mut() {
                kept.insert(format!("art:{id}"), files.into());
            }
        }
        Ok(format!("{status} {}", joined(&words)))
    })
    .await
}

/// The ids of an art command: joined with `,`, `-` for none.
fn ids_of(word: &str) -> Vec<&str> {
    match word {
        "-" => Vec::new(),
        ids => ids.split(',').collect(),
    }
}

/// `OpenRomArt(ids)` on both connections at the same time, and an `OpenRom(rom)` meanwhile:
/// `reply <status> <status>|<status>`, the art calls' first ("ok" before another), or the error of
/// the one that has none.
async fn art_both(first: &Connection, second: &Connection, ids: &str, rom: &str) -> String {
    let art = futures_lite::future::zip(
        open_art(first, ROM_ART, ids, None),
        open_art(second, ROM_ART, ids, None),
    );
    let ((a, b), rom) = futures_lite::future::zip(art, open_rom(first, rom, MAX_FDS, None)).await;
    let mut statuses = Vec::new();
    for reply in [a, b, rom] {
        match reply.split(' ').collect::<Vec<_>>().as_slice() {
            ["reply", status, ..] => statuses.push((*status).to_owned()),
            _ => return reply,
        }
    }
    if statuses[1] == "ok" {
        statuses.swap(0, 1);
    }
    format!("reply {} {}|{}", statuses[0], statuses[1], statuses[2])
}

/// `OpenRom(id, max_fds)`: `reply <status> <names>` or `error <why>`; with `keep`, the fds go into
/// `kept`.
async fn open_rom(conn: &Connection, id: &str, max_fds: u32, keep: Option<&mut Kept>) -> String {
    let reply = conn
        .call_method(
            Some(BUS_NAME),
            OBJECT_PATH,
            Some(ROMS),
            "OpenRom",
            &(id, max_fds),
        )
        .await;
    let msg = match reply {
        Ok(msg) => msg,
        Err(err) => return failed(&err),
    };
    match members_of(&msg) {
        Ok((status, files)) => {
            let names: Vec<String> = files.iter().map(|(name, _)| name.clone()).collect();
            if let Some(kept) = keep {
                kept.insert(id.to_owned(), files);
            }
            format!("reply {status} {}", joined(&names))
        }
        Err(err) => format!("error {err}"),
    }
}

/// The SHA-1 of each file's bytes, read from its start; `unreadable:<name>:<why>` for one that
/// cannot be.
fn sha1s_from_start(files: &mut [(String, std::fs::File)]) -> Result<Vec<String>, String> {
    use std::io::{Read, Seek, SeekFrom};
    let mut sha1s = Vec::with_capacity(files.len());
    for (name, file) in files.iter_mut() {
        let mut bytes = Vec::new();
        file.seek(SeekFrom::Start(0))
            .and_then(|_| file.read_to_end(&mut bytes))
            .map_err(|err| format!("unreadable:{name}:{err}"))?;
        sha1s.push(ruya_platform::mock::sha1_hex(&bytes));
    }
    Ok(sha1s)
}

/// The SHA-1s of the kept fds of `id` (`art:<id>` for an `art-keep`), each read from its start:
/// `reply ok <sha1s>`.
fn read_kept(kept: &mut Kept, id: &str) -> String {
    let Some(files) = kept.get_mut(id) else {
        return "error not-kept".to_owned();
    };
    match sha1s_from_start(files) {
        Ok(sha1s) => format!("reply ok {}", joined(&sha1s)),
        Err(err) => format!("error {err}"),
    }
}

/// The Roms commands: the reply line's words after `reply`/`error`.
async fn roms_command(conn: &Connection, words: &[&str]) -> String {
    match words {
        ["request", _, scope, json] => match args_of(json) {
            Ok(args) => {
                door_call(conn, ROMS, "RequestRomAccess", &(*scope, args), |m| {
                    let (status, request): (String, String) = body(m)?;
                    Ok(format!(
                        "{status} {}",
                        if request.is_empty() { "-" } else { &request }
                    ))
                })
                .await
            }
            Err(err) => format!("error {err}"),
        },
        ["cancel", _, request] => {
            door_call(conn, ROMS, "CancelRomAccess", &(*request,), body::<String>).await
        }
        [command @ ("list" | "discs" | "identified" | "available" | "header" | "art-token"), _, scope] =>
        {
            let command = *command;
            door_call(conn, ROMS, "ListRoms", &(*scope, 0u32, 500u32), |m| {
                let (status, roms): (String, Vec<Map<String, zbus::OwnedVariant>>) = body(m)?;
                let words: Vec<String> = roms
                    .iter()
                    .filter_map(|r| {
                        let id = r.get("id").and_then(|v| <&str>::try_from(&**v).ok())?;
                        // `?` for a record without the key of its signature.
                        let value = match command {
                            "discs" | "header" => r
                                .get(command)
                                .and_then(|v| u32::try_from(&**v).ok())
                                .map(|n| n.to_string()),
                            "identified" | "available" => r
                                .get(command)
                                .and_then(|v| bool::try_from(&**v).ok())
                                .map(|b| b.to_string()),
                            "art-token" => art_word(r),
                            _ => return Some(id.to_owned()),
                        };
                        Some(format!("{id}:{}", value.unwrap_or_else(|| "?".to_owned())))
                    })
                    .collect();
                Ok(format!("{status} {}", joined(&words)))
            })
            .await
        }
        ["art", _, ids] => open_art(conn, ROM_ART, ids, None).await,
        _ => "error unknown-command".to_owned(),
    }
}

/// A record's `art` as a word: `-` for "", `None` when it has no `art` of signature s (RUY-1796).
fn art_word(r: &Map<String, OwnedVariant>) -> Option<String> {
    r.get("art")
        .and_then(|v| <&str>::try_from(&**v).ok())
        .map(|art| dash(art).to_owned())
}

/// `-` for an empty word.
fn dash(word: &str) -> &str {
    if word.is_empty() {
        "-"
    } else {
        word
    }
}

/// The string value of `key` in a record, "" when absent or of another type.
fn text_of<'a>(record: &'a Map<String, OwnedVariant>, key: &str) -> &'a str {
    record
        .get(key)
        .and_then(|v| <&str>::try_from(&**v).ok())
        .unwrap_or_default()
}

/// A ManageJob record as `<id>:<state>:<mine>:<added>,<duplicates>,<not_games>,<problems>,<bytes_added>`
/// (`?` for a `mine` that is no boolean, a count that is no `u` and bytes that are no `t`); a move's as
/// `<id>:<state>:<mine>:<location>:<moved>,<problems>,<bytes_moved>`.
fn job_words(job: &Map<String, OwnedVariant>) -> String {
    let mine = job
        .get("mine")
        .and_then(|v| bool::try_from(&**v).ok())
        .map_or_else(|| "?".to_owned(), |b| b.to_string());
    let count = |key: &str| {
        job.get(key)
            .and_then(|v| u32::try_from(&**v).ok())
            .map_or_else(|| "?".to_owned(), |n| n.to_string())
    };
    let bytes = |key: &str| {
        job.get(key)
            .and_then(|v| u64::try_from(&**v).ok())
            .map_or_else(|| "?".to_owned(), |n| n.to_string())
    };
    if text_of(job, "kind") == ROM_MOVE {
        return format!(
            "{}:{}:{mine}:{}:{},{},{}",
            text_of(job, "id"),
            text_of(job, "state"),
            text_of(job, "location"),
            count("moved"),
            count("problems"),
            bytes("bytes_moved")
        );
    }
    let counts = ["added", "duplicates", "not_games", "problems"].map(count);
    format!(
        "{}:{}:{mine}:{},{}",
        text_of(job, "id"),
        text_of(job, "state"),
        counts.join(","),
        bytes("bytes_added")
    )
}

/// One JSON value as a D-Bus variant's value: a string, a boolean or a string array.
fn value_of(json: &str) -> Result<Variant<'static>, String> {
    let wrapped = format!(r#"{{"v":{json}}}"#);
    args_of(&wrapped)?
        .remove("v")
        .ok_or_else(|| "bad-args:no-value".to_owned())
}

/// A JSON array of ids.
fn ids_arg(json: &str) -> Result<Vec<String>, String> {
    Vec::<String>::try_from(value_of(json)?).map_err(|e| format!("bad-args:{e}"))
}

type Records = Vec<Map<String, OwnedVariant>>;

/// `(status, records)` as `<status> <the records' words joined>`.
fn listed(
    m: &zbus::Message,
    word: impl Fn(&Map<String, OwnedVariant>) -> String,
) -> Result<String, String> {
    let (status, records): (String, Records) = body(m)?;
    let words: Vec<String> = records.iter().map(word).collect();
    Ok(format!("{status} {}", joined(&words)))
}

/// `(status, request)` as `<status> <request>`.
fn requested(m: &zbus::Message) -> Result<String, String> {
    let (status, request): (String, String) = body(m)?;
    Ok(format!("{status} {}", dash(&request)))
}

/// The RomsManage commands (module doc): the reply line's words after `reply`/`error`.
async fn manage_command(conn: &Connection, words: &[&str]) -> String {
    let id_of = |r: &Map<String, OwnedVariant>| text_of(r, "id").to_owned();
    match words {
        ["entries", _, json] => match args_of(json) {
            Ok(filter) => {
                door_call(
                    conn,
                    ROMS_MANAGE,
                    "ListEntries",
                    &(filter, 0u32, 500u32),
                    |m| listed(m, id_of),
                )
                .await
            }
            Err(err) => format!("error {err}"),
        },
        ["entries-art", _, json] => match args_of(json) {
            Ok(filter) => {
                let word = |r: &Map<String, OwnedVariant>| {
                    let art = art_word(r).unwrap_or_else(|| "?".to_owned());
                    format!("{}:{art}", text_of(r, "id"))
                };
                door_call(
                    conn,
                    ROMS_MANAGE,
                    "ListEntries",
                    &(filter, 0u32, 500u32),
                    |m| listed(m, word),
                )
                .await
            }
            Err(err) => format!("error {err}"),
        },
        ["systems", _] => {
            door_call(conn, ROMS_MANAGE, "ListSystems", &(), |m| {
                let (status, systems): (String, Vec<(String, String, u32, u64)>) = body(m)?;
                let words: Vec<String> = systems
                    .iter()
                    .filter(|s| s.2 > 0)
                    .map(|(id, _, entries, _)| format!("{id}:{entries}"))
                    .collect();
                Ok(format!("{status} {}", joined(&words)))
            })
            .await
        }
        ["candidates", _, id, query] => {
            let query = if *query == "-" { "" } else { query };
            door_call(conn, ROMS_MANAGE, "Candidates", &(*id, query), |m| {
                listed(m, |r| text_of(r, "match").to_owned())
            })
            .await
        }
        ["fix", _, id, json] => match args_of(json) {
            Ok(fix) => door_call(conn, ROMS_MANAGE, "FixMatch", &(*id, fix), body::<String>).await,
            Err(err) => format!("error {err}"),
        },
        ["set-system", _, system, json] => match ids_arg(json) {
            Ok(ids) => {
                let word = |r: &Map<String, OwnedVariant>| {
                    let [id, reason, twin] = ["id", "reason", "twin"].map(|key| text_of(r, key));
                    format!("{id}:{reason}:{}", dash(twin))
                };
                door_call(conn, ROMS_MANAGE, "SetSystem", &(ids, *system), |m| {
                    listed(m, word)
                })
                .await
            }
            Err(err) => format!("error {err}"),
        },
        ["delete", _, json] => match ids_arg(json) {
            Ok(ids) => door_call(conn, ROMS_MANAGE, "Delete", &(ids,), requested).await,
            Err(err) => format!("error {err}"),
        },
        ["import", _, json] => match args_of(json) {
            Ok(args) => door_call(conn, ROMS_MANAGE, "StartImport", &(args,), requested).await,
            Err(err) => format!("error {err}"),
        },
        ["play", _, id] => door_call(conn, ROMS_MANAGE, "Play", &(*id,), requested).await,
        ["has-app", _, id] => {
            door_call(conn, ROMS_MANAGE, "HasApp", &(*id,), |m| {
                let (status, has_app): (String, bool) = body(m)?;
                Ok(format!("{status} {has_app}"))
            })
            .await
        }
        ["default-app", _, system] => {
            door_call(conn, ROMS_MANAGE, "DefaultApp", &(*system,), |m| {
                let (status, name, chosen, installed): (String, String, bool, bool) = body(m)?;
                Ok(format!("{status} {chosen}:{installed}:{}", dash(&name)))
            })
            .await
        }
        ["choose-app", _, system] => {
            door_call(
                conn,
                ROMS_MANAGE,
                "ChooseDefaultApp",
                &(*system,),
                requested,
            )
            .await
        }
        ["locations", _] => {
            door_call(conn, ROMS_MANAGE, "ListLocations", &(), |m| {
                listed(m, id_of)
            })
            .await
        }
        ["settings", _] => {
            door_call(conn, ROMS_MANAGE, "GetSettings", &(), |m| {
                let (status, settings): (String, Map<String, OwnedVariant>) = body(m)?;
                let artwork = settings
                    .get("artwork")
                    .and_then(|v| bool::try_from(&**v).ok())
                    .map_or_else(|| "?".to_owned(), |b| b.to_string());
                Ok(format!("{status} artwork:{artwork}"))
            })
            .await
        }
        ["set", _, key, json] => match value_of(json) {
            Ok(value) => {
                door_call(
                    conn,
                    ROMS_MANAGE,
                    "SetSetting",
                    &(*key, value),
                    body::<String>,
                )
                .await
            }
            Err(err) => format!("error {err}"),
        },
        ["jobs", _] => {
            door_call(conn, ROMS_MANAGE, "ListJobs", &(), |m| listed(m, job_words)).await
        }
        ["cancel-job", _, job] => {
            door_call(conn, ROMS_MANAGE, "CancelJob", &(*job,), body::<String>).await
        }
        ["import-available", _] => {
            door_call(conn, ROMS_MANAGE, "ImportAvailable", &(), |m| {
                let (status, available): (String, bool) = body(m)?;
                Ok(format!("{status} {available}"))
            })
            .await
        }
        ["manage-art", _, ids] => open_art(conn, (ROMS_MANAGE, "OpenArt"), ids, None).await,
        ["delete-artwork", _] => {
            door_call(conn, ROMS_MANAGE, "DeleteArtwork", &(), body::<String>).await
        }
        ["move", _, location, json] => match args_of(json) {
            Ok(filter) => {
                let body = (filter, *location, no_args());
                door_call(conn, ROMS_MANAGE, "Move", &body, requested).await
            }
            Err(err) => format!("error {err}"),
        },
        ["add-location", _, json] => match args_of(json) {
            Ok(args) => door_call(conn, ROMS_MANAGE, "AddLocation", &(args,), requested).await,
            Err(err) => format!("error {err}"),
        },
        ["remove-location", _, location] => {
            let body = (*location, no_args());
            door_call(conn, ROMS_MANAGE, "RemoveLocation", &body, requested).await
        }
        _ => "error unknown-command".to_owned(),
    }
}

/// An `args` dict without a key.
fn no_args() -> Map<String, Variant<'static>> {
    Map::new()
}

/// A SavesJob record as `<id>:<kind>:<state>:<status>:<reason>`.
fn saves_job_words(job: &Map<String, OwnedVariant>) -> String {
    let word = |key| dash(text_of(job, key));
    let words = ["id", "kind", "state", "status", "reason"].map(word);
    words.join(":")
}

/// `true` or `false`; `?` for a key that is no boolean.
fn flag(record: &Map<String, OwnedVariant>, key: &str) -> String {
    let value = record.get(key).and_then(|v| bool::try_from(&**v).ok());
    value.map_or_else(|| "?".to_owned(), |b| b.to_string())
}

/// `records` each as `word`, joined; an error when one carries a path (the mock's texts have no `/`).
fn saves_words(
    records: &Records,
    word: impl Fn(&Map<String, OwnedVariant>) -> String,
) -> Result<String, String> {
    if let Some(bad) = records.iter().find(|r| format!("{r:?}").contains('/')) {
        return Err(format!("a-path-in:{bad:?}"));
    }
    Ok(joined(&records.iter().map(word).collect::<Vec<_>>()))
}

/// A Player record as `<slot>:<away>:<rrggbb>:<name>`, once it is what the contract says and no more.
fn player_words(player: &Map<String, OwnedVariant>) -> Result<String, String> {
    let bad = |why: &str| Err(format!("{why}:{player:?}"));
    let keys: Map<&str, String> = player
        .iter()
        .map(|(k, v)| (k.as_str(), v.value_signature().to_string()))
        .collect();
    let want = PLAYER_KEYS.iter().map(|(k, s)| (*k, (*s).to_owned()));
    if keys != want.collect() {
        return bad("not-the-contracts-keys");
    }
    let shares = flag(player, "shared") != "false"
        || !text_of(player, "id").is_empty()
        || !text_of(player, "avatar").is_empty();
    if shares
        || ["p1", "p2", "p3"]
            .iter()
            .any(|p| format!("{player:?}").contains(p))
    {
        return bad("says-who-it-is");
    }
    let number = |key: &str| u32::try_from(&*player[key]).unwrap_or(u32::MAX);
    Ok(format!(
        "{}:{}:{:06x}:{}",
        number("slot"),
        flag(player, "away"),
        number("color"),
        text_of(player, "name").replace(' ', "_")
    ))
}

/// The SavesManage commands (module doc): the reply line's words after `reply`/`error`.
async fn saves_command(conn: &Connection, words: &[&str]) -> String {
    let page = |offset: &str, limit: &str| {
        let number = |text: &str| text.parse::<u32>().unwrap_or(u32::MAX);
        (number(offset), number(limit))
    };
    // A page `(status, total, records)`.
    let paged = |m: &zbus::Message, word: fn(&Map<String, OwnedVariant>) -> String| {
        let (status, total, records): (String, u32, Records) = body(m)?;
        Ok(format!("{status} {total} {}", saves_words(&records, word)?))
    };
    let slot = |r: &Map<String, OwnedVariant>| {
        let damaged = flag(r, "damaged") == "true";
        let damaged = if damaged { ":damaged" } else { "" };
        format!("{}.{}{damaged}", text_of(r, "kind"), text_of(r, "slot"))
    };
    let version = |r: &Map<String, OwnedVariant>| {
        let slots = r.get("slots").and_then(|v| v.try_clone().ok());
        let slots = slots.and_then(|v| Vec::<Map<String, OwnedVariant>>::try_from(v).ok());
        let slots = slots.filter(|_| flag(r, "slots_not_listed") == "false");
        let slots = slots.map_or_else(|| "-".to_owned(), |s| s.len().to_string());
        let reason = dash(text_of(r, "reason"));
        format!("{}:{reason}:{}:{slots}", text_of(r, "id"), flag(r, "kept"))
    };
    match words {
        ["saves", _, offset, limit] => {
            door_call(conn, SAVES_MANAGE, "ListGames", &page(offset, limit), |m| {
                type Answer = (String, u32, Records, Records, Map<String, OwnedVariant>);
                let (status, total, games, apps, summary): Answer = body(m)?;
                let id = |r: &Map<String, OwnedVariant>| text_of(r, "id").to_owned();
                let app = |r: &Map<String, OwnedVariant>| {
                    let name = text_of(r, "app_name").replace(' ', "_");
                    format!("{}:{}:{}", text_of(r, "app"), dash(&name), flag(r, "full"))
                };
                let reading = match (&*status, &*flag(&summary, "known")) {
                    ("ok", "false") if flag(&summary, "listing") == "true" => " reading",
                    ("ok", "true") => "",
                    ("ok", _) => return Err("a-summary-that-does-not-say".into()),
                    _ => "",
                };
                let (games, apps) = (saves_words(&games, id)?, saves_words(&apps, app)?);
                Ok(format!("{status} {total} {games} {apps}{reading}"))
            })
            .await
        }
        ["slots", _, game, offset, limit] => {
            let (offset, limit) = page(offset, limit);
            let body = (*game, offset, limit);
            door_call(conn, SAVES_MANAGE, "ListSlots", &body, |m| paged(m, slot)).await
        }
        [command @ ("versions" | "damaged"), _, of, offset, limit] => {
            let member = match *command {
                "versions" => "ListVersions",
                _ => "ListDamaged",
            };
            let (offset, limit) = page(offset, limit);
            let body = (*of, offset, limit);
            door_call(conn, SAVES_MANAGE, member, &body, |m| paged(m, version)).await
        }
        ["saves-jobs", _] => {
            door_call(conn, SAVES_MANAGE, "ListJobs", &(), |m| {
                let (status, jobs): (String, Records) = body(m)?;
                Ok(format!("{status} {}", saves_words(&jobs, saves_job_words)?))
            })
            .await
        }
        ["keep", _, game] => door_call(conn, SAVES_MANAGE, "Keep", &(*game,), requested).await,
        ["set-kept", _, version, kept] => {
            let body = (*version, *kept == "true");
            door_call(conn, SAVES_MANAGE, "SetKept", &body, requested).await
        }
        _ => "error unknown-command".to_owned(),
    }
}

/// The peer process: commands on stdin until it closes.
pub fn serve() -> ExitCode {
    let out: Out = Arc::new(Mutex::new(std::io::stdout()));
    let mut conns: Vec<Option<Connection>> = Vec::new();
    let mut kept = Kept::new();
    for line in std::io::stdin().lock().lines() {
        let Ok(line) = line else { break };
        let words: Vec<&str> = line.split_whitespace().collect();
        let conn_at = |w: Option<&&str>| w.and_then(|n| n.parse::<usize>().ok());
        match words.as_slice() {
            ["open"] => {
                let n = conns.len();
                match futures_lite::future::block_on(open(n, out.clone())) {
                    Ok(c) => {
                        conns.push(Some(c));
                        say(&out, &format!("opened {n}"));
                    }
                    Err(err) => say(&out, &format!("failed open: {err}")),
                }
            }
            ["call", _, member] => {
                let n = conn_at(words.get(1));
                let reply = match n.and_then(|n| conns.get(n)).and_then(Option::as_ref) {
                    Some(c) => futures_lite::future::block_on(call(c, member)),
                    None => "error no-such-connection".into(),
                };
                let (kind, rest) = reply.split_once(' ').unwrap_or((&reply, ""));
                say(&out, &format!("{kind} {} {rest}", n.unwrap_or(usize::MAX)));
            }
            [command, n, ..] if ROMS_COMMANDS.contains(command) => {
                // The JSON of `request` is one word only when it has no space: keep it whole.
                let words: Vec<&str> = if *command == "request" {
                    line.splitn(4, ' ').collect()
                } else {
                    words.clone()
                };
                let n = n.parse::<usize>().ok();
                let reply = match n.and_then(|n| conns.get(n)).and_then(Option::as_ref) {
                    Some(c) => futures_lite::future::block_on(roms_command(c, &words)),
                    None => "error no-such-connection".into(),
                };
                let (kind, rest) = reply.split_once(' ').unwrap_or((&reply, ""));
                say(&out, &format!("{kind} {} {rest}", n.unwrap_or(usize::MAX)));
            }
            ["players", n] => {
                let conn = n.parse::<usize>().ok().and_then(|n| conns.get(n));
                let reply = match conn.and_then(Option::as_ref) {
                    Some(c) => futures_lite::future::block_on(door_call(
                        c,
                        PLAYERS,
                        "GetPlayers",
                        &(),
                        |m| {
                            let (status, players): (String, Records) = body(m)?;
                            let words: Result<Vec<String>, String> =
                                players.iter().map(player_words).collect();
                            Ok(format!("{status} {}", joined(&words?)))
                        },
                    )),
                    None => "error no-such-connection".into(),
                };
                let (kind, rest) = reply.split_once(' ').unwrap_or((&reply, ""));
                say(&out, &format!("{kind} {n} {rest}"));
            }
            [command, n, ..] if SAVES_COMMANDS.contains(command) => {
                let n = n.parse::<usize>().ok();
                let reply = match n.and_then(|n| conns.get(n)).and_then(Option::as_ref) {
                    Some(c) => futures_lite::future::block_on(saves_command(c, &words)),
                    None => "error no-such-connection".into(),
                };
                let (kind, rest) = reply.split_once(' ').unwrap_or((&reply, ""));
                say(&out, &format!("{kind} {} {rest}", n.unwrap_or(usize::MAX)));
            }
            [command, n, ..] if MANAGE_COMMANDS.iter().any(|(c, _)| c == command) => {
                // A JSON argument is the last word and stays whole: split into exactly as many
                // words as the command has.
                let arity = MANAGE_COMMANDS
                    .iter()
                    .find(|(c, _)| c == command)
                    .map_or(0, |(_, a)| *a);
                let words: Vec<&str> = line.splitn(arity, ' ').collect();
                let n = n.parse::<usize>().ok();
                let reply = match n.and_then(|n| conns.get(n)).and_then(Option::as_ref) {
                    Some(c) => futures_lite::future::block_on(manage_command(c, &words)),
                    None => "error no-such-connection".into(),
                };
                let (kind, rest) = reply.split_once(' ').unwrap_or((&reply, ""));
                say(&out, &format!("{kind} {} {rest}", n.unwrap_or(usize::MAX)));
            }
            [command @ ("open-rom" | "open-rom-keep" | "art-keep"), n, id] => {
                let n = n.parse::<usize>().ok();
                let reply = match n.and_then(|n| conns.get(n)).and_then(Option::as_ref) {
                    Some(c) if *command == "art-keep" => {
                        futures_lite::future::block_on(open_art(c, ROM_ART, id, Some(&mut kept)))
                    }
                    Some(c) => {
                        let keep = (*command == "open-rom-keep").then_some(&mut kept);
                        futures_lite::future::block_on(open_rom(c, id, MAX_FDS, keep))
                    }
                    None => "error no-such-connection".into(),
                };
                let (kind, rest) = reply.split_once(' ').unwrap_or((&reply, ""));
                say(&out, &format!("{kind} {} {rest}", n.unwrap_or(usize::MAX)));
            }
            ["open-rom", n, id, max] => {
                let conn = n.parse::<usize>().ok().and_then(|n| conns.get(n));
                let reply = match (conn.and_then(Option::as_ref), max.parse()) {
                    (Some(c), Ok(max)) => {
                        futures_lite::future::block_on(open_rom(c, id, max, None))
                    }
                    _ => "error no-such-connection".into(),
                };
                let (kind, rest) = reply.split_once(' ').unwrap_or((&reply, ""));
                say(&out, &format!("{kind} {n} {rest}"));
            }
            ["art-both", n, m, ids, rom] => {
                let conn = |n: &str| conns.get(n.parse::<usize>().ok()?)?.as_ref();
                let reply = match (conn(n), conn(m)) {
                    (Some(first), Some(second)) => {
                        futures_lite::future::block_on(art_both(first, second, ids, rom))
                    }
                    _ => "error no-such-connection".into(),
                };
                let (kind, rest) = reply.split_once(' ').unwrap_or((&reply, ""));
                say(&out, &format!("{kind} {n} {rest}"));
            }
            ["read-kept", n, id] => {
                let reply = read_kept(&mut kept, id);
                let (kind, rest) = reply.split_once(' ').unwrap_or((&reply, ""));
                say(&out, &format!("{kind} {n} {rest}"));
            }
            ["close", _] => {
                let n = conn_at(words.get(1)).unwrap_or(usize::MAX);
                if let Some(c) = conns.get_mut(n).and_then(Option::take) {
                    let _ = futures_lite::future::block_on(c.close());
                }
                say(&out, &format!("closed {n}"));
            }
            _ => say(&out, &format!("failed unknown command: {line}")),
        }
    }
    ExitCode::SUCCESS
}

/// The runner's side of one peer process.
pub struct Peer {
    child: Child,
    stdin: ChildStdin,
    lines: Receiver<String>,
    /// Signals that arrived while something else was awaited, per connection.
    signals: HashMap<usize, VecDeque<String>>,
}

impl Peer {
    /// A peer that is the scenario app `app` (a name the scenario lacks: an unsandboxed caller).
    pub fn spawn(app: &str) -> Result<Peer, String> {
        let exe = std::env::current_exe().map_err(|e| format!("no runner path: {e}"))?;
        let mut child = Command::new(exe)
            .arg("peer")
            .env(APP_ENV, app)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .map_err(|e| format!("peer not started: {e}"))?;
        let stdin = child.stdin.take().ok_or("peer has no stdin")?;
        let stdout = child.stdout.take().ok_or("peer has no stdout")?;
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for line in BufReader::new(stdout).lines() {
                let Ok(line) = line else { break };
                if tx.send(line).is_err() {
                    break;
                }
            }
        });
        Ok(Peer {
            child,
            stdin,
            lines: rx,
            signals: HashMap::new(),
        })
    }

    fn send(&mut self, line: &str) -> Result<(), String> {
        writeln!(self.stdin, "{line}")
            .and_then(|()| self.stdin.flush())
            .map_err(|e| format!("peer gone: {e}"))
    }

    /// The next line that is not a signal (signals are kept for [`Peer::signal`]).
    fn answer(&mut self) -> Result<String, String> {
        let until = Instant::now() + PATIENCE;
        loop {
            let line = self.line(until)?;
            if !self.keep_signal(&line) {
                return Ok(line);
            }
        }
    }

    fn line(&self, until: Instant) -> Result<String, String> {
        let left = until.saturating_duration_since(Instant::now());
        match self.lines.recv_timeout(left) {
            Ok(line) => Ok(line),
            Err(RecvTimeoutError::Timeout) => Err("the peer did not answer in time".into()),
            Err(RecvTimeoutError::Disconnected) => Err("the peer exited".into()),
        }
    }

    /// Queues `line` if it is a signal.
    fn keep_signal(&mut self, line: &str) -> bool {
        let Some(rest) = line.strip_prefix("signal ") else {
            return false;
        };
        let Some((n, sig)) = rest.split_once(' ') else {
            return false;
        };
        let Ok(n) = n.parse() else { return false };
        self.signals.entry(n).or_default().push_back(sig.to_owned());
        true
    }

    /// Opens a connection; its number.
    pub fn open(&mut self) -> Result<usize, String> {
        self.send("open")?;
        let line = self.answer()?;
        line.strip_prefix("opened ")
            .and_then(|n| n.parse().ok())
            .ok_or_else(|| format!("open: {line}"))
    }

    /// Calls `member` on connection `n`: the status, or `error <name>` for a D-Bus error.
    pub fn call(&mut self, n: usize, member: &str) -> Result<String, String> {
        self.command(&format!("call {n} {member}"))
    }

    /// Sends a call command (`call`, or a Roms one: module doc): the reply's words after
    /// `reply <n>`, or `error <name>` for an error.
    pub fn command(&mut self, command: &str) -> Result<String, String> {
        self.send(command)?;
        let line = self.answer()?;
        let mut words = line.splitn(3, ' ');
        match (words.next(), words.next(), words.next()) {
            (Some("reply"), _, Some(rest)) => Ok(rest.to_owned()),
            (Some("error"), _, Some(name)) => Ok(format!("error {name}")),
            // A command can be a megabyte (the oversized-request case): name its start only.
            _ => Err(format!(
                "{}: {line}",
                command.chars().take(80).collect::<String>()
            )),
        }
    }

    pub fn close(&mut self, n: usize) -> Result<(), String> {
        self.send(&format!("close {n}"))?;
        let line = self.answer()?;
        if line == format!("closed {n}") {
            Ok(())
        } else {
            Err(format!("close: {line}"))
        }
    }

    /// The next signal connection `n` received, waiting for it: `Member [arg] unicast|...`.
    pub fn signal(&mut self, n: usize) -> Result<String, String> {
        let until = Instant::now() + PATIENCE;
        loop {
            if let Some(sig) = self.signals.get_mut(&n).and_then(VecDeque::pop_front) {
                return Ok(sig);
            }
            let line = self
                .line(until)
                .map_err(|e| format!("no signal on connection {n}: {e}"))?;
            if !self.keep_signal(&line) {
                return Err(format!("unexpected line from the peer: {line}"));
            }
        }
    }
}

impl Drop for Peer {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}
