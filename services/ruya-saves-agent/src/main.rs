//! /usr/libexec/ruya-saves-agent: one request on standard input, its answer on standard output, exit
//! (docs/specs/08-saves.md §4.1). ruya-session runs it as the profile's user; it has no bus, no network
//! and no state of its own. Exit 0 whenever there is an answer, a refusal included; 1 without one.

use std::io::{self, Read, Write};
use std::path::PathBuf;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use ruya_saves_agent::disk::{AppFolders, DiskStore};
use ruya_saves_agent::run::{self, Apps, Out};
use ruya_saves_agent::version::Now;
use ruya_saves_format::answer::Status;
use ruya_saves_format::request::{Request, MAX_REQUEST};

fn main() {
    let mut stdout = io::BufWriter::new(io::stdout().lock());
    let answered = answer(&mut |line| writeln!(stdout, "{line}"));
    if let Err(e) = answered.and_then(|()| stdout.flush()) {
        eprintln!("ruya-saves-agent: {:?}", e.to_string());
        std::process::exit(1);
    }
}

fn answer(out: Out) -> io::Result<()> {
    let mut bytes = Vec::new();
    let mut stdin = io::stdin().lock().take(MAX_REQUEST + 1);
    stdin.read_to_end(&mut bytes)?;
    let Some(request) = Request::parse(&bytes) else {
        eprintln!("ruya-saves-agent: bad request");
        return run::refuse(Status::BadRequest, out);
    };
    let home = std::env::var_os("HOME").map(PathBuf::from);
    if home.is_none() {
        eprintln!("ruya-saves-agent: no HOME, so no apps");
    }
    let started = Instant::now();
    let clock = move || started.elapsed();
    if let Request::List { skip } = &request {
        let apps = AppFolders::apps(home.as_deref());
        return run::list(
            &apps,
            &AppFolders::stores(home.as_deref()),
            skip,
            &clock,
            out,
        );
    }
    let Some(id) = request.app() else {
        return run::refuse(Status::BadRequest, out);
    };
    let state = std::env::var_os("STATE_DIRECTORY");
    let store = match DiskStore::open(state.as_deref(), id) {
        Ok(Some(store)) => store,
        Ok(None) => return run::refuse(Status::NoStore, out),
        Err(e) => {
            eprintln!("ruya-saves-agent: {id}: the store: {:?}", e.to_string());
            return run::refuse(Status::NoStore, out);
        }
    };
    let time = SystemTime::now().duration_since(UNIX_EPOCH);
    let time = time.map_or(0, |t| t.as_secs() as i64);
    let day = |time| ruya_calendar::day_of(time, ruya_calendar::system_utc_offset_secs(time));
    let now = Now {
        time,
        trusted: request.clock_trusted(),
        day: &day,
        clock: &clock,
    };
    let app = match &request {
        Request::Version { .. } => AppFolders::apps(home.as_deref()).open(id),
        _ => Ok(None),
    };
    let app = match app {
        Ok(app) => app,
        Err(e) => {
            eprintln!("ruya-saves-agent: {id}: its folder: {:?}", e.to_string());
            return run::stop(Status::Failed, id, &store, &now, out);
        }
    };
    run::write(&request, &store, app.as_ref(), &now, out)
}
