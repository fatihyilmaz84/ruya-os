use super::*;
use ruya_saves_format::answer::{End, LeftOut, SaveLine, Slot};
use ruya_saves_format::names::version_name;

const APP: &str = "org.example.A";
const DAY: i64 = 86_400;

fn version(n: u64, game: Option<&str>, reason: Reason, bytes: u64) -> Version<'static> {
    Version {
        version: version_name(n, &"0123456789abcdef".repeat(2)).into(),
        game: game.map(|g| g.to_owned().into()),
        time: Some(n as i64 * DAY),
        reason: Some(reason),
        bytes,
        ..Version::default()
    }
}

fn line(game: Option<&str>, bytes: u64) -> GameLine<'static> {
    GameLine {
        game: game.map(|g| g.to_owned().into()),
        title: None,
        system: None,
        bytes,
        changed_at: 5,
        changed: true,
        too_large: false,
        unreadable: false,
        states_left_out: false,
        slots: Vec::new(),
    }
}

fn app(games: Vec<GameLine<'static>>, versions: Vec<Version<'static>>, stays: u64) -> App<'static> {
    App {
        app: APP.into(),
        journal: false,
        games,
        bytes: versions.iter().map(|v| v.bytes).sum(),
        versions,
        stays,
        full: false,
        left_out: LeftOut::default(),
    }
}

fn list(apps: Vec<App<'static>>) -> List {
    let end = End {
        end: true,
        apps: apps.len(),
        left_out: false,
        limit: Some(100),
    };
    List { apps, end }
}

fn catalogue(app: App<'static>) -> Catalogue {
    let mut catalogue = Catalogue::default();
    catalogue.take_list(list(vec![app]));
    catalogue
}

#[test]
fn a_games_line_and_its_versions_are_one_game() {
    let titled = |mut v: Version<'static>, title: &str| {
        v.title = Some(title.to_owned().into());
        v
    };
    let all = catalogue(app(
        vec![line(Some("main"), 7), line(Some("new"), 9)],
        vec![
            version(4, Some("gone"), Reason::Deleted, 3),
            titled(version(3, Some("main"), Reason::Played, 2), "Newer"),
            titled(version(2, Some("main"), Reason::Played, 1), "Older"),
            version(1, None, Reason::Played, 4),
        ],
        0,
    ));
    let game = |name: Option<&str>| all.game(&game_id(APP, name)).expect("there").clone();
    let main = game(Some("main"));
    assert_eq!((main.versions, main.versions_bytes, main.bytes), (2, 3, 7));
    assert_eq!((main.title.as_deref(), main.changed), (Some("Newer"), 5));
    assert_eq!((game(Some("new")).versions, main.deleted), (0, false));
    let gone = game(Some("gone"));
    assert_eq!((gone.deleted, gone.deleted_until), (true, Some(34 * DAY)));
    assert_eq!((gone.bytes, gone.changed), (0, 4 * DAY));
    // The app was a block once, and its version of that time is there still.
    assert!(!game(None).deleted);
    assert_eq!(all.versions(&main).count(), 2);
    // The newest first, whatever the app.
    let order: Vec<_> = all.games().iter().map(|g| g.changed).collect();
    assert_eq!(order, [4 * DAY, DAY, 5, 5]);
    // An id is of one game or version alone, and says nothing.
    let mut ids: Vec<_> = all.games().iter().map(|g| g.id.clone()).collect();
    ids.push(game_id("org.example.B", Some("main")));
    ids.push(version_id(APP, "main"));
    assert!(ids.iter().all(|id| ruya_ids::valid_entry_id(id)));
    ids.sort();
    ids.dedup();
    assert_eq!(ids.len(), 6);
}

#[test]
fn a_change_is_of_the_games_that_are_another() {
    let main = || line(Some("main"), 7);
    let one = version(1, Some("main"), Reason::Played, 7);
    let mut all = catalogue(app(vec![main(), line(None, 1)], vec![one.clone()], 7));
    let same = list(vec![app(vec![main(), line(None, 1)], vec![one.clone()], 7)]);
    assert_eq!(all.take_list(same), Changes::default());
    let id = |name| game_id(APP, name);
    // Another size, a new one and one that is gone.
    let other = app(
        vec![line(Some("main"), 8), line(Some("new"), 1)],
        vec![one],
        7,
    );
    let mut changes = all.take_list(list(vec![other]));
    changes.games.sort();
    let mut want = vec![id(None), id(Some("main")), id(Some("new"))];
    want.sort();
    assert_eq!((changes.games, changes.more), (want, false));
    let gone = all.take_list(list(vec![]));
    assert_eq!((gone.games.len(), gone.more), (2, true));
}

#[test]
fn what_the_new_version_takes_the_place_of() {
    let gib = |n: u64| n;
    let needs = |versions: Vec<Version<'static>>, stays, reason| {
        let app = app(vec![line(Some("main"), gib(10))], versions, stays);
        needs(&app, &app.games[0], reason)
    };
    let v = |n, reason, bytes| version(n, Some("main"), reason, bytes);
    let (played, found) = (Reason::Played, Reason::Found);
    assert_eq!(needs(vec![], 0, played), 10);
    // The newest automatic one goes, the played one below it too after a normal end alone.
    let two = || vec![v(3, found, 4), v(2, played, 2), v(1, played, 1)];
    assert_eq!(needs(two(), 6, played), 10);
    assert_eq!(needs(two(), 6, found), 12);
    // One that is both stays when nobody saw the end.
    let one = || vec![v(2, played, 2), v(1, played, 1)];
    assert_eq!(needs(one(), 2, played), 10);
    assert_eq!(needs(one(), 2, found), 12);
    // Kept and deleted ones, and another game's, give no place.
    let mut kept = v(4, Reason::Kept, 3);
    kept.kept = true;
    let mut other = v(5, played, 5);
    other.game = Some("other".into());
    let others = vec![other, kept, v(3, Reason::Deleted, 2)];
    assert_eq!(needs(others, 10, played), 20);
    // States that are left out for their size take no room.
    let slot = |kind, size| Slot {
        kind,
        slot: "slot1".into(),
        damaged: false,
        newer: false,
        picture: false,
        save: Some(SaveLine {
            title: None,
            progress: None,
            saved_at: 1,
            size,
            play_seconds: 0,
            auto: false,
            compat: None,
            format_id: None,
        }),
    };
    let mut big = line(Some("main"), 900);
    big.states_left_out = true;
    big.slots = vec![slot(SlotKind::Save, 3), slot(SlotKind::State, 897)];
    let app = app(vec![big], vec![], 0);
    assert_eq!(super::needs(&app, &app.games[0], played), 3);
}

#[test]
fn a_delete_is_overdue_after_30_days_or_when_its_time_cannot_be_right() {
    let now = 100 * DAY;
    let due = |time: Option<i64>, below: Option<i64>| {
        let deleted = Version {
            time,
            ..version(2, Some("main"), Reason::Deleted, 1)
        };
        let older = Version {
            time: below,
            ..version(1, Some("main"), Reason::Played, 1)
        };
        !catalogue(app(vec![], vec![deleted, older], 1))
            .overdue(now)
            .is_empty()
    };
    assert!(due(Some(70 * DAY), Some(1)));
    assert!(!due(Some(70 * DAY + 1), Some(1)));
    assert!(due(None, Some(1)));
    assert!(due(Some(now + 1), Some(1)), "still to come");
    assert!(due(Some(80 * DAY), Some(90 * DAY)), "before an older one");
    assert!(!due(Some(80 * DAY), Some(now + 1)), "that one says nothing");
    // A run would write nothing there.
    let mut stuck = app(vec![], vec![version(1, None, Reason::Deleted, 1)], 1);
    stuck.journal = true;
    assert_eq!(catalogue(stuck).overdue(now), [""; 0]);
}
