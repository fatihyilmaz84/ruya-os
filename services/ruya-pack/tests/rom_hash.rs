//! `rom-hash` (RUY-2065) answers what an import of the same files records: every case is run
//! through the command and through `ruya_romimport`'s import of the whole folder.

mod common;

use common::*;
use ruya_fs::walk::{DirSource, Listing, Meta, ScanSource};
use ruya_fs::Dir;
use ruya_pack::zipw::{write_zip, Entry, FileSrc, Item, Options};
use ruya_pack::Outcome;
use ruya_romimport::digest;
use ruya_romimport::import::{self, Drive};
use ruya_romimport::stage::{MemoryStage, NoStage};
use ruya_romimport::wire::{Message, Request, Wanted};
use ruya_systems::{fixture, Systems, IMAGE_SYSTEMS};
use serde_json::{json, Value};
use std::fs::File;
use std::io;
use std::path::Path;
use std::time::Duration;

/// A folder as the import helper reads a drive.
struct Folder {
    dir: Dir,
    source: DirSource,
}

impl Folder {
    fn new(dir: &Path) -> Folder {
        Folder {
            dir: Dir::open(dir).unwrap(),
            source: DirSource::new(Dir::open(dir).unwrap()),
        }
    }
}

impl ScanSource for Folder {
    fn list(&self, dir: &str, max: usize, stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        self.source.list(dir, max, stop)
    }
    fn stat(&self, path: &str) -> Result<Meta, String> {
        self.source.stat(path)
    }
}

impl Drive for Folder {
    type File = File;
    fn open(&self, rel: &str) -> io::Result<File> {
        self.dir.open_file(Path::new(rel))
    }
}

/// What an import of `dir` records: (sha1, system or `""` as its scan shows it) of each entry.
fn imported(dir: &Path) -> Vec<(String, String)> {
    let folder = Folder::new(dir);
    let systems = Systems::parse(IMAGE_SYSTEMS).unwrap();
    let now = || Duration::ZERO;
    let (mut entries, mut scan) = (Vec::new(), Vec::new());
    let import = Request::Import {
        wanted: Wanted::Every,
        leave_out: false,
    };
    let mut stage = MemoryStage::default();
    import::run(&folder, &systems, &import, &mut stage, &mut entries, &now).unwrap();
    let mut none = NoStage;
    import::run(
        &folder,
        &systems,
        &Request::Scan { leave_out: false },
        &mut none,
        &mut scan,
        &now,
    )
    .unwrap();
    let sha1s = entries.iter().filter_map(|m| match m {
        Message::Entry(e) => Some(e.sha1_hex()),
        _ => None,
    });
    let groups = scan.iter().filter_map(|m| match m {
        Message::ScanEntry(e) => Some(e.group.clone()),
        _ => None,
    });
    sha1s.zip(groups).collect()
}

fn rom_hash(dir: &Path, name: &str) -> Outcome {
    run_p(&["rom-hash"], &[&dir.join(name)])
}

/// The one game of `name`, held to the import of its folder, which holds nothing else.
fn as_imported(dir: &Path, name: &str) -> (Value, Outcome) {
    let o = rom_hash(dir, name);
    assert_ok(&o);
    let games = o.json["games"].as_array().unwrap();
    let told: Vec<(String, String)> = games
        .iter()
        .map(|g| {
            (
                g["sha1"].as_str().unwrap().to_owned(),
                g["system"].as_str().unwrap_or("").to_owned(),
            )
        })
        .collect();
    assert_eq!(told, imported(dir), "{}", o.text);
    assert_eq!(told.len(), 1);
    (games[0].clone(), o.clone())
}

/// A file of a zip.
fn entry(name: &str, data: &[u8]) -> Entry<'static> {
    Entry {
        name: name.into(),
        item: Item::File {
            src: FileSrc::Bytes(data.to_vec()),
            size: data.len() as u64,
            crc: None,
            executable: false,
        },
    }
}

fn warnings(o: &Outcome) -> Vec<&str> {
    let all = o.json["warnings"].as_array().unwrap();
    all.iter().map(|w| w["code"].as_str().unwrap()).collect()
}

fn bytes(tag: u8, len: usize) -> Vec<u8> {
    (0..len).map(|n| (n % 251) as u8 ^ tag).collect()
}

/// The paste-ready line is one object `requires.rom[].dumps` takes.
#[test]
fn a_headered_smc_has_its_dumps_hash() {
    let dir = tempfile::tempdir().unwrap();
    let dump = bytes(1, 4096);
    put(
        dir.path(),
        "Game.smc",
        &[vec![0xaa; 512], dump.clone()].concat(),
    );
    let (game, o) = as_imported(dir.path(), "Game.smc");
    let sha1 = digest::of(&dump).sha1_hex();
    assert_eq!(game["system"], json!("snes"));
    assert_eq!(game["sha1"], json!(sha1));
    assert_eq!(
        (&game["size"], &game["header"]),
        (&json!(4096), &json!(512))
    );
    assert_eq!(warnings(&o), Vec::<&str>::new());
    let line = o.text.lines().find_map(|l| l.trim().strip_prefix("dumps"));
    let pasted: Value = serde_json::from_str(line.unwrap()).unwrap();
    assert_eq!(pasted, json!({"sha1": sha1, "size": 4096}));
}

/// The hash is the largest data track's, not the first one's; the audio track is larger still.
#[test]
fn a_cue_has_its_largest_data_tracks_hash() {
    let dir = tempfile::tempdir().unwrap();
    let boot = fixture::ps1_disc("rom-hash");
    let main = bytes(3, boot.len() + 2048);
    put(dir.path(), "a.bin", &boot);
    put(dir.path(), "b.bin", &main);
    put(dir.path(), "c.bin", &bytes(4, main.len() + 2352));
    put(
        dir.path(),
        "Game.cue",
        b"FILE \"a.bin\" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n\
          FILE \"b.bin\" BINARY\n  TRACK 02 MODE2/2352\n    INDEX 01 00:00:00\n\
          FILE \"c.bin\" BINARY\n  TRACK 03 AUDIO\n    INDEX 01 00:00:00\n",
    );
    let (game, o) = as_imported(dir.path(), "Game.cue");
    assert_eq!(game["system"], json!("psx"), "signed in its boot track");
    assert_eq!(game["sha1"], json!(digest::of(&main).sha1_hex()));
    assert_eq!(game["primary"], json!("b.bin"));
    assert_eq!(game["size"], json!(main.len()));
    assert!(o.text.contains("the hash is of b.bin"), "{}", o.text);
}

#[test]
fn a_gdi_has_its_largest_data_tracks_hash() {
    let dir = tempfile::tempdir().unwrap();
    let main = bytes(5, 8192);
    put(dir.path(), "track01.bin", &bytes(6, 2048));
    put(dir.path(), "track02.raw", &bytes(7, 9000));
    put(dir.path(), "track03.bin", &main);
    put(
        dir.path(),
        "Game.gdi",
        b"3\n1 0 4 2048 track01.bin 0\n2 450 0 2352 track02.raw 0\n3 45000 4 2048 track03.bin 0\n",
    );
    let (game, _) = as_imported(dir.path(), "Game.gdi");
    assert_eq!(game["system"], json!("dreamcast"));
    assert_eq!(game["sha1"], json!(digest::of(&main).sha1_hex()));
}

#[test]
fn an_m3u_has_its_first_discs_hash() {
    let dir = tempfile::tempdir().unwrap();
    let first = fixture::ps1_disc("disc 1");
    for (n, disc) in [(1, first.clone()), (2, fixture::ps1_disc("disc 2"))] {
        let cue =
            format!("FILE \"d{n}.bin\" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n");
        put(dir.path(), &format!("d{n}.bin"), &disc);
        put(dir.path(), &format!("d{n}.cue"), cue.as_bytes());
    }
    put(dir.path(), "Game.m3u", b"d1.cue\nd2.cue\n");
    let (game, _) = as_imported(dir.path(), "Game.m3u");
    assert_eq!(game["kind"], json!("m3u"));
    assert_eq!(game["system"], json!("psx"));
    assert_eq!(game["sha1"], json!(digest::of(&first).sha1_hex()));
}

/// The hash is the container's, so it comes with a warning; its bytes name no system either.
#[test]
fn a_chd_has_its_own_hash_and_a_warning() {
    let dir = tempfile::tempdir().unwrap();
    let chd = fixture::chd_container("rom-hash");
    put(dir.path(), "Game.chd", &chd);
    let (game, o) = as_imported(dir.path(), "Game.chd");
    assert_eq!(game["system"], Value::Null);
    assert_eq!(game["sha1"], json!(digest::of(&chd).sha1_hex()));
    assert_eq!(warnings(&o), ["rom.no_system", "rom.packed"]);
}

/// An archive's game has the unpacked file's hash, and the system its unpacked bytes sign: the
/// helper's scan leaves that to the mover, so the system is not compared with it here.
#[test]
fn a_zipped_disc_has_the_unpacked_files_hash_and_signs() {
    let dir = tempfile::tempdir().unwrap();
    let disc = fixture::ps1_disc("zipped");
    let entries = vec![entry("Game.bin", &disc), entry("readme.txt", b"hello")];
    let out = File::create(dir.path().join("Game.zip")).unwrap();
    write_zip(out, entries, Options::default()).unwrap();
    let o = rom_hash(dir.path(), "Game.zip");
    assert_ok(&o);
    let games = o.json["games"].as_array().unwrap();
    assert_eq!(games.len(), 1, "{}", o.text);
    assert_eq!(games[0]["path"], json!("Game.zip/Game.bin"));
    assert_eq!(games[0]["system"], json!("psx"));
    assert_eq!(games[0]["sha1"], json!(digest::of(&disc).sha1_hex()));
}

#[test]
fn what_the_import_refuses_is_a_problem() {
    let dir = tempfile::tempdir().unwrap();
    put(dir.path(), "notes.txt", b"no game");
    put(dir.path(), "boot.iso", &fixture::linux_iso());
    for name in ["notes.txt", "boot.iso"] {
        let o = rom_hash(dir.path(), name);
        assert_eq!(o.exit, 1, "{}", o.text);
        assert_eq!(problem_codes(&o), ["rom.not_a_game"]);
        assert_eq!(o.json["games"], json!([]));
    }
    put(
        dir.path(),
        "Game.cue",
        b"FILE \"gone.bin\" BINARY\n  TRACK 01 MODE1/2048\n",
    );
    let o = rom_hash(dir.path(), "Game.cue");
    assert_eq!(o.exit, 1);
    assert_eq!(problem_codes(&o), ["rom.refused"]);
    let problem = &o.json["problems"][0];
    assert_eq!(problem["reason"], json!("member-missing"));
    let message = problem["message"].as_str().unwrap();
    assert!(message.contains("(gone.bin)"), "{message}");
}

/// The import's problems of the descriptor `path`, when the whole folder is a drive.
fn refused(dir: &Path, path: &str) -> Vec<String> {
    let folder = Folder::new(dir);
    let systems = Systems::parse(IMAGE_SYSTEMS).unwrap();
    let import = Request::Import {
        wanted: Wanted::Every,
        leave_out: false,
    };
    let (mut stage, mut sent) = (MemoryStage::default(), Vec::new());
    let now = || Duration::ZERO;
    import::run(&folder, &systems, &import, &mut stage, &mut sent, &now).unwrap();
    sent.iter()
        .filter_map(|m| match m {
            Message::Problem {
                problem, path: at, ..
            } if at == path => Some(problem.as_str().to_owned()),
            _ => None,
        })
        .collect()
}

/// A cue that names a folder is refused as the import refuses it, and what is in the folder is not
/// looked at, also when it holds the same names.
#[test]
fn a_cue_that_names_a_folder_is_refused_as_the_import_does() {
    let cue = b"FILE \"t.bin\" BINARY\n  TRACK 01 MODE1/2048\n";
    let empty = tempfile::tempdir().unwrap();
    std::fs::create_dir(empty.path().join("t.bin")).unwrap();
    let same = tempfile::tempdir().unwrap();
    put(same.path(), "t.bin/Game.cue", cue);
    put(same.path(), "t.bin/t.bin", &bytes(8, 2048));
    for dir in [empty.path(), same.path()] {
        put(dir, "Game.cue", cue);
        let o = rom_hash(dir, "Game.cue");
        assert_eq!(o.exit, 1, "{}", o.text);
        assert_eq!(o.json["games"], json!([]));
        let problems = o.json["problems"].as_array().unwrap();
        let reasons: Vec<&str> = problems
            .iter()
            .map(|p| p["reason"].as_str().unwrap())
            .collect();
        assert_eq!(reasons, ["member-not-file"]);
        assert_eq!(reasons, refused(dir, "Game.cue"));
        assert!(o.text.contains("member-not-file (t.bin)"), "{}", o.text);
    }
}

/// Every name with the problem that refuses the set is told, the names with another problem not.
#[test]
fn a_set_is_refused_with_the_names_at_fault() {
    let dir = tempfile::tempdir().unwrap();
    put(
        dir.path(),
        "Game.cue",
        b"FILE \"../a.bin\" BINARY\n  TRACK 01 MODE1/2048\n\
          FILE \"gone.bin\" BINARY\n  TRACK 02 MODE1/2048\n\
          FILE \"sub/b.bin\" BINARY\n  TRACK 03 MODE1/2048\n",
    );
    let o = rom_hash(dir.path(), "Game.cue");
    assert_eq!(o.exit, 1);
    let problem = &o.json["problems"][0];
    assert_eq!(problem["reason"], json!("member-not-sibling"));
    let message = problem["message"].as_str().unwrap();
    assert!(message.contains("(../a.bin, sub/b.bin)"), "{message}");
}

/// A message names the first four files and counts the rest, however many a set names in vain.
#[test]
fn a_set_that_misses_many_files_names_the_first_four() {
    let dir = tempfile::tempdir().unwrap();
    for (count, told) in [
        (4, "(0, 1, 2, 3)."),
        (5, "(0, 1, 2, 3 and 1 more)."),
        (3000, "(0, 1, 2, 3 and 2996 more)."),
    ] {
        let cue: String = (0..count).map(|n| format!("FILE {n} BINARY\n")).collect();
        put(dir.path(), "Game.cue", cue.as_bytes());
        let o = rom_hash(dir.path(), "Game.cue");
        let problem = &o.json["problems"][0];
        assert_eq!(problem["reason"], json!("member-missing"), "{count}");
        let message = problem["message"].as_str().unwrap();
        assert!(message.ends_with(told), "{message}");
    }
}

/// The names at fault are told with their own set's problem, not with the one after it.
#[test]
fn a_problem_without_names_does_not_get_the_last_sets() {
    let dir = tempfile::tempdir().unwrap();
    let entries = vec![
        entry(
            "a.cue",
            b"FILE \"gone.bin\" BINARY\n  TRACK 01 MODE1/2048\n",
        ),
        entry("b.cue", b"\xff"),
        entry("more.zip", b"PK"),
    ];
    let out = File::create(dir.path().join("Games.zip")).unwrap();
    write_zip(out, entries, Options::default()).unwrap();
    let o = rom_hash(dir.path(), "Games.zip");
    let problems = o.json["problems"].as_array().unwrap();
    let of = |path: &str| {
        let at = problems.iter().position(|p| p["path"] == json!(path));
        let at = at.unwrap_or_else(|| panic!("no problem of {path}: {}", o.text));
        (at, problems[at]["message"].as_str().unwrap())
    };
    assert_eq!(problems.len(), 3, "{}", o.text);
    let (set, message) = of("Games.zip/a.cue");
    assert!(message.ends_with("member-missing (gone.bin)."), "{message}");
    let (next, message) = of("Games.zip/b.cue");
    assert_eq!(next, set + 1, "the one right after the set");
    assert!(message.ends_with("set-bad."), "{message}");
    let (_, message) = of("Games.zip/more.zip");
    assert!(message.ends_with("nested-archive."), "{message}");
}

/// Every packed format has the warning, which names it; an unpacked one has none.
#[test]
fn a_packed_file_has_a_warning() {
    let dir = tempfile::tempdir().unwrap();
    for (n, ext) in [
        "cso", "pbp", "gcz", "rvz", "wux", "wua", "wbfs", "adz", "dms", "adf",
    ]
    .into_iter()
    .enumerate()
    {
        let name = format!("Game.{ext}");
        put(dir.path(), &name, &bytes(20 + n as u8, 2048));
        let o = rom_hash(dir.path(), &name);
        assert_ok(&o);
        assert_eq!(warnings(&o).contains(&"rom.packed"), ext != "adf", "{ext}");
        let told = o.text.contains(&format!("the .{ext} file as it is"));
        assert_eq!(told, ext != "adf", "{}", o.text);
    }
}

/// The same game twice in an archive is one game with its hash, and a warning that names the copy.
#[test]
fn a_game_twice_in_an_archive_is_listed_once() {
    let dir = tempfile::tempdir().unwrap();
    let (nes, gb) = (bytes(11, 4096), bytes(12, 2048));
    let entries = vec![
        entry("Again.nes", &nes),
        entry("Game.gb", &gb),
        entry("Game.nes", &nes),
    ];
    let out = File::create(dir.path().join("Games.zip")).unwrap();
    write_zip(out, entries, Options::default()).unwrap();
    let o = rom_hash(dir.path(), "Games.zip");
    assert_ok(&o);
    let games = o.json["games"].as_array().unwrap();
    let paths: Vec<&str> = games.iter().map(|g| g["path"].as_str().unwrap()).collect();
    assert_eq!(paths, ["Games.zip/Again.nes", "Games.zip/Game.gb"]);
    assert_eq!(warnings(&o), ["rom.duplicate"]);
    let warning = &o.json["warnings"][0];
    assert_eq!(warning["path"], json!("Games.zip/Game.nes"));
    assert!(
        o.text.contains("system and hash as Games.zip/Again.nes"),
        "{}",
        o.text
    );
}

/// The games of an archive come with its problems: `ok` is false and the hashes are right.
#[test]
fn an_archive_gives_its_games_and_its_problems() {
    let dir = tempfile::tempdir().unwrap();
    let (nes, gb) = (bytes(9, 4096), bytes(10, 2048));
    let entries = vec![
        entry("Game.gb", &gb),
        entry("Game.nes", &nes),
        entry("more.zip", b"PK"),
        entry(
            "sub/Two.cue",
            b"FILE \"two.bin\" BINARY\n  TRACK 01 MODE1/2048\n",
        ),
    ];
    let out = File::create(dir.path().join("Games.zip")).unwrap();
    write_zip(out, entries, Options::default()).unwrap();
    let o = rom_hash(dir.path(), "Games.zip");
    assert_eq!((o.exit, &o.json["ok"]), (1, &json!(false)), "{}", o.text);
    let games = o.json["games"].as_array().unwrap();
    let mut sha1s: Vec<&str> = games.iter().map(|g| g["sha1"].as_str().unwrap()).collect();
    sha1s.sort_unstable();
    let mut want = [digest::of(&nes).sha1_hex(), digest::of(&gb).sha1_hex()];
    want.sort_unstable();
    assert_eq!(sha1s, want);
    let problems = o.json["problems"].as_array().unwrap();
    let mut told: Vec<(&str, &str)> = problems
        .iter()
        .map(|p| (p["path"].as_str().unwrap(), p["reason"].as_str().unwrap()))
        .collect();
    told.sort_unstable();
    assert_eq!(
        told,
        [
            ("Games.zip/more.zip", "nested-archive"),
            ("Games.zip/sub/Two.cue", "member-missing")
        ]
    );
    assert!(o.text.contains("member-missing (two.bin)"), "{}", o.text);
}

/// An empty file is no dump, alone or as a set's track; `size` is never 0.
#[test]
fn an_empty_file_is_refused() {
    let dir = tempfile::tempdir().unwrap();
    put(dir.path(), "Game.sfc", b"");
    put(dir.path(), "track.bin", b"");
    put(
        dir.path(),
        "Game.cue",
        b"FILE \"track.bin\" BINARY\n  TRACK 01 MODE1/2048\n",
    );
    for name in ["Game.sfc", "Game.cue"] {
        let o = rom_hash(dir.path(), name);
        assert_eq!(o.exit, 1, "{}", o.text);
        assert_eq!(problem_codes(&o), ["rom.empty"]);
        assert_eq!(o.json["games"], json!([]));
        assert!(!o.text.contains("dumps"), "{}", o.text);
    }
}

#[test]
fn a_missing_file_is_an_io_error_and_a_folder_is_usage() {
    let dir = tempfile::tempdir().unwrap();
    assert_eq!(rom_hash(dir.path(), "gone.sfc").exit, 3);
    assert_eq!(run_p(&["rom-hash"], &[dir.path()]).exit, 2);
    assert_eq!(run(&["rom-hash"]).exit, 2);
}
