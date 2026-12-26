//! RUY-144: the two ends of GameData1.ListEntries agree. The records ruya-gamedata serves (its own
//! `entry_record`, from an index it parsed) become ruya-library's items: one item per entry, a
//! cue/bin set one item, the system's name from the same systems file, and the Library1 record
//! of each with the ROM keys.

use ruya_gamedata::art_folder::classify;
use ruya_gamedata::collection::Collection;
use ruya_gamedata::dbus::entry_record;
use ruya_gamedata::index::{Filter, Index};
use ruya_gamedata::locations::Reach;
use ruya_ids::ArtRole;
use ruya_library::catalog::Source;
use ruya_library::dbus::{installation_record, record};
use ruya_library::games::{group, GameChoices};
use ruya_library::roms::{self, SystemNames};
use ruya_systems::Systems;
use zbus::zvariant::OwnedValue;

const SYSTEMS: &str = "[[system]]\nid = \"psx\"\nname = \"PlayStation\"\nlibretro = \"Sony - PlayStation\"\n\
                       [[system]]\nid = \"snes\"\nname = \"Super Nintendo\"\nlibretro = \"Nintendo - SNES\"\n";
const SET: &str = "0123456789abcdef0123456789abcdef";
const SINGLE: &str = "fedcba9876543210fedcba9876543210";
/// The art token GameData1 serves for the set (a stored cover's, RUY-1796).
const ART: &str = "182e8d6ec395c799";
const BEHIND: &str = "717e";
/// The drive the single file is on.
const DRIVE: &str = "d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0d0";

fn served() -> (Vec<ruya_library::dbus::Dict>, SystemNames) {
    let systems = Systems::parse(SYSTEMS).unwrap();
    let sha = |c: char| c.to_string().repeat(40);
    let text = format!(
        r#"{{"version": 1, "entries": [
            {{"id": "{SET}", "system": "psx", "title": "Ashen Odyssey", "region": "Europe", "primary": 1,
              "discs": 2, "added": 1764460800,
              "members": [{{"name": "Ashen Odyssey.m3u", "size": 60, "sha1": "{}"}},
                          {{"name": "Ashen Odyssey (Disc 1).chd", "size": 4096, "sha1": "{}"}},
                          {{"name": "Ashen Odyssey (Disc 2).chd", "size": 4096, "sha1": "{}"}}]}},
            {{"id": "{SINGLE}", "system": "snes", "title": "Cosmic Kart", "discs": 1, "added": 1764460801,
              "location": "{DRIVE}",
              "members": [{{"name": "Cosmic Kart.sfc", "size": 1, "sha1": "{}"}}]}}]}}"#,
        sha('a'),
        sha('b'),
        sha('c'),
        sha('d')
    );
    let (index, left_out) = Index::parse(&text, &systems).unwrap();
    assert!(left_out.is_empty(), "{left_out:?}");
    let collection = Collection::new(systems.clone(), Ok(index));
    let page = collection
        .entries(&Filter::default(), 0, roms::PAGE)
        .unwrap();
    let names = SystemNames::new(
        systems
            .list()
            .iter()
            .map(|s| (s.id.as_str(), s.name.as_str())),
    );
    // The set has box art and a title picture (GameData1's tokens), the single file has none.
    let files = [(ArtRole::Cover, ART), (ArtRole::Title, BEHIND)];
    let files = files.map(|(role, token)| ruya_ids::art_file_name(SET, role, token).unwrap());
    let (art, _) = classify(files.map(|name| (name.into(), 1)), &|_| None);
    (
        page.into_iter()
            .map(|e| entry_record(e, &art, Reach::Here))
            .collect(),
        names,
    )
}

#[test]
fn gamedatas_records_are_one_item_per_entry() {
    let (records, names) = served();
    let (items, left_out) = roms::items(&records, &names);
    assert_eq!(left_out, 0);
    assert_eq!(
        items.len(),
        2,
        "a three-file set and a single file are two items"
    );
    let set = items.iter().find(|i| i.id == format!("rom:{SET}")).unwrap();
    assert_eq!(set.source, Source::Rom);
    assert_eq!(set.title, "Ashen Odyssey");
    let rom = set.rom.as_ref().unwrap();
    assert_eq!(
        (rom.system.as_str(), rom.system_name.as_str()),
        ("psx", "PlayStation")
    );
    assert_eq!(rom.region.as_deref(), Some("Europe"));
    assert_eq!((rom.members, rom.discs), (3, 2));
    assert!(rom.available, "the internal collection is always there");

    // The Library1 record of the set: its ROM keys, one installation, nothing to launch.
    let games = group(&items, &GameChoices::default());
    let game = games.iter().find(|g| g.id == set.id).unwrap();
    let r = record(game);
    let text = |k: &str| String::try_from(r[k].try_clone().unwrap()).unwrap();
    let number = |k: &str| u32::try_from(r[k].try_clone().unwrap()).unwrap();
    assert_eq!(text("source"), "rom");
    assert_eq!(text("launch"), "");
    assert_eq!(text("rom_system_name"), "PlayStation");
    assert_eq!(text("rom_region"), "Europe");
    assert_eq!((number("rom_members"), number("rom_discs")), (3, 2));
    // RUY-1985: the bytes of all three members GameData1 served, and no port uses it.
    assert_eq!(
        u64::try_from(r["rom_size"].try_clone().unwrap()).unwrap(),
        8252
    );
    assert_eq!(
        Vec::<String>::try_from(r["rom_ports"].try_clone().unwrap()).unwrap(),
        Vec::<String>::new()
    );
    // RUY-1880: `added` is when the library first saw the entry (the store stamps it, `added.rs`),
    // never GameData1's own `added` of the entry: the item leaves roms.rs unknown.
    assert_eq!(i64::try_from(r["added"].try_clone().unwrap()).unwrap(), 0);
    let installs: Vec<std::collections::HashMap<String, OwnedValue>> =
        Vec::try_from(r["installations"].try_clone().unwrap()).unwrap();
    assert_eq!(installs.len(), 1);
    let kart = games
        .iter()
        .find(|g| g.id == format!("rom:{SINGLE}"))
        .unwrap();
    // RUY-2329: where each is: the console, and the drive.
    let place = |install: &std::collections::HashMap<String, OwnedValue>| {
        String::try_from(install["location"].try_clone().unwrap()).unwrap()
    };
    assert_eq!(place(&installs[0]), "internal");
    assert_eq!(place(&installation_record(kart.preferred(), true)), DRIVE);
    assert!(
        !record(kart).contains_key("rom_region"),
        "no region: absent"
    );
    // RUY-1799: the served tokens are the item's pictures, the files the art store named; the
    // entry without art lists none (the a{ss} is empty).
    let covers = |g: &ruya_library::games::Game| {
        std::collections::HashMap::<String, String>::try_from(record(g)["art"].try_clone().unwrap())
            .unwrap()
    };
    assert_eq!(
        covers(game),
        std::collections::HashMap::from([
            (
                "cover".to_owned(),
                format!("/var/lib/ruyaos/romart/{SET}-cover-{ART}.webp")
            ),
            (
                "title".to_owned(),
                format!("/var/lib/ruyaos/romart/{SET}-title-{BEHIND}.webp")
            ),
        ])
    );
    assert!(covers(kart).is_empty());
    // RUY-1590: one file is one disc, the count GameData1 served.
    let one = u32::try_from(record(kart)["rom_discs"].try_clone().unwrap()).unwrap();
    assert_eq!(one, 1);
}
