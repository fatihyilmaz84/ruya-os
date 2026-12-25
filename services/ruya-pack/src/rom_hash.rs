//! `rom-hash <file>`: the system and the SHA-1 the console records for a ROM, ready for a
//! package's `requires.rom` (05 section 4.1, RUY-2065).
//!
//! Nothing is judged or hashed here: the command runs the console's own import
//! ([`ruya_romimport::import::run`]) over a drive that shows the named file alone ([`OneRom`]), so
//! copier headers, archives, the primary track of a set and every refusal are the import's. For a
//! cue, gdi or m3u the drive also shows the files it names. The folder's names are listed only
//! then, and no other file of it is opened. The system is `Systems::group_signed`'s, as the
//! console's mover asks it.

use crate::args::{parse, Spec};
use crate::fixes::codes;
use crate::report::{Item, Reply, Stop};
use crate::Context;
use ruya_fs::walk::{DirSource, Listing, Meta, ScanSource};
use ruya_fs::Dir;
use ruya_ids::set_kind;
use ruya_romimport::import::{self, Drive, Ended, Sink};
use ruya_romimport::limits::{MAX_DESCRIPTOR, MAX_WALKED};
use ruya_romimport::names::archive_kind;
use ruya_romimport::sets::named;
use ruya_romimport::stage::Stage;
use ruya_romimport::wire::{Entry, EntryKind, Message, Request, Wanted};
use ruya_romimport::Problem;
use ruya_systems::{Boot, Group, OpenOnRead, ReadAt, Signed, Systems, IMAGE_SYSTEMS};
use serde_json::{json, Value};
use std::cell::Cell;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fs::File;
use std::io::{self, BufReader, Read, Write};
use std::path::Path;
use std::rc::Rc;
use std::time::Instant;

const SPEC: Spec = Spec {
    values: &[],
    switches: &[],
    positionals: (1, 1),
};

/// The most an archive's files take in the temporary folder: 8 GiB, which holds the image of a
/// dual-layer DVD (8.5 GB). The import itself unpacks up to 32 GiB, too much to write unasked to a
/// developer's temporary folder for a small hostile archive. A larger file is hashed unpacked, with
/// no temporary file.
const MAX_SCRATCH: u64 = 8 << 30;

/// The most files one message names: a playlist can name thousands.
const MAX_NAMED: usize = 4;

/// The extensions of the disc and disk formats that pack or leave out part of what they hold, with
/// bytes that depend on the tool and settings that made the file: its hash is no other copy's.
/// `systems.toml` lists most of them as extensions of their systems, but not that they are packed.
const PACKED: [&str; 10] = [
    "chd", "cso", "pbp", "gcz", "rvz", "wux", "wua", "wbfs", "adz", "dms",
];

/// The drive the import sees: the named file, and what it names when it is a set's descriptor.
struct OneRom {
    dir: Dir,
    source: DirSource,
    shown: BTreeSet<String>,
}

impl OneRom {
    fn new(folder: &Path, name: &str) -> io::Result<OneRom> {
        let mut rom = OneRom {
            dir: Dir::open(folder)?,
            source: DirSource::new(Dir::open(folder)?),
            shown: BTreeSet::from([name.to_owned()]),
        };
        if set_kind(name).is_some() {
            let siblings = rom.dir.list(Path::new(""), MAX_WALKED, &|| false)?.names;
            // The discs of an m3u name files in turn; a set nests no deeper.
            for descriptor in rom.show_named_by(name, &siblings) {
                rom.show_named_by(&descriptor, &siblings);
            }
        }
        Ok(rom)
    }

    /// Shows the files the descriptor `name` names, and returns those. A file that is no
    /// descriptor, or one that does not open or read, names none: the import says why.
    fn show_named_by(&mut self, name: &str, siblings: &[String]) -> Vec<String> {
        let files = set_kind(name)
            .and_then(|kind| {
                let mut text = Vec::new();
                let file = self.dir.open_file(Path::new(name)).ok()?;
                file.take(MAX_DESCRIPTOR).read_to_end(&mut text).ok()?;
                named(kind, &text, siblings).ok()
            })
            .unwrap_or_default();
        self.shown.extend(files.iter().cloned());
        files
    }
}

impl ScanSource for OneRom {
    /// A folder a descriptor names is there, and told to be no file; what is in it is not shown.
    fn list(&self, dir: &str, _max: usize, _stop: &dyn Fn() -> bool) -> Result<Listing, String> {
        let mut listing = Listing::default();
        if dir == DirSource::ROOT {
            listing.names = self.shown.iter().cloned().collect();
        }
        Ok(listing)
    }

    fn stat(&self, path: &str) -> Result<Meta, String> {
        self.source.stat(path)
    }
}

impl Drive for OneRom {
    type File = BufReader<File>;

    fn open(&self, rel: &str) -> io::Result<BufReader<File>> {
        self.dir.open_file(Path::new(rel)).map(BufReader::new)
    }
}

/// Where the import writes its copies: nowhere for a file that is on the disk already, and to
/// unnamed temporary files for what it unpacks, whose signature is read after the import, as the
/// console's mover reads it. A full disk is then a failed write.
struct Scratch {
    unpacked: Option<BTreeMap<u32, File>>,
    /// The bytes the temporary files may still take.
    left: Rc<Cell<u64>>,
    /// A write was refused because it would take more.
    full: Rc<Cell<bool>>,
}

impl Scratch {
    /// For the file `name`: temporary files of `max` bytes at most when it is an archive.
    fn new(name: &str, max: u64) -> Scratch {
        Scratch {
            unpacked: archive_kind(name).map(|_| BTreeMap::new()),
            left: Rc::new(Cell::new(max)),
            full: Rc::default(),
        }
    }
}

/// A temporary file being written, its bytes taken off [`Scratch::left`].
struct Bounded {
    file: File,
    left: Rc<Cell<u64>>,
    full: Rc<Cell<bool>>,
}

impl Write for Bounded {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        let Some(left) = self.left.get().checked_sub(buf.len() as u64) else {
            self.full.set(true);
            return Err(io::Error::other("the temporary files are at their limit"));
        };
        // What a failed or short write leaves over stays taken: the bound is never passed.
        self.left.set(left);
        self.file.write_all(buf)?;
        Ok(buf.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        self.file.flush()
    }
}

impl Stage for Scratch {
    fn create(&mut self, id: u32) -> io::Result<Box<dyn Write>> {
        let Some(files) = &mut self.unpacked else {
            return Ok(Box::new(io::sink()));
        };
        let file = tempfile::tempfile()?;
        files.insert(id, file.try_clone()?);
        Ok(Box::new(Bounded {
            file,
            left: Rc::clone(&self.left),
            full: Rc::clone(&self.full),
        }))
    }

    fn remove(&mut self, id: u32) -> io::Result<()> {
        if let Some(file) = self.unpacked.as_mut().and_then(|files| files.remove(&id)) {
            self.left.set(self.left.get() + file.metadata()?.len());
        }
        Ok(())
    }

    /// The bound is [`Bounded`]'s: exact, and told apart from a full disk.
    fn free_bytes(&self) -> io::Result<u64> {
        Ok(u64::MAX)
    }
}

/// What the import says, in its order: each message, and the names at fault of the refused set it
/// is about.
#[derive(Default)]
struct Heard {
    messages: Vec<(Message, Vec<String>)>,
    /// Told before the message they belong to.
    at_fault: Vec<String>,
}

impl Sink for Heard {
    fn send(&mut self, msg: &Message) -> io::Result<()> {
        let names = std::mem::take(&mut self.at_fault);
        self.messages.push((msg.clone(), names));
        Ok(())
    }

    fn journal(&mut self, _line: &str) {}

    fn at_fault(&mut self, names: Vec<String>) {
        self.at_fault = names;
    }
}

/// The entry's system as the console's mover decides it: by its names, else by its boot track.
fn sign<'s>(
    systems: &'s Systems,
    entry: &Entry,
    drive: &OneRom,
    stage: &mut Scratch,
) -> io::Result<Signed<'s>> {
    let names = entry.members.iter().map(|m| m.name.as_str());
    let boot = &entry.members[usize::from(entry.boot)];
    let mut src = OpenOnRead::new(|| -> io::Result<File> {
        match &mut stage.unpacked {
            Some(files) => files
                .remove(&boot.staged)
                .ok_or_else(|| io::ErrorKind::NotFound.into()),
            None => drive.dir.open_file(Path::new(&boot.name)),
        }
    });
    systems.group_signed(
        ruya_ids::disc_descriptor(names),
        &entry.members[usize::from(entry.primary)].name,
        Boot {
            name: &boot.name,
            at: entry.boot_at,
        },
        &mut src as &mut dyn ReadAt,
    )
}

/// The files a message names: the first [`MAX_NAMED`], and how many more there are.
fn name_files(names: &[String]) -> String {
    let (first, more) = names.split_at(names.len().min(MAX_NAMED));
    let mut text = first.join(", ");
    if !more.is_empty() {
        text.push_str(&format!(" and {} more", more.len()));
    }
    text
}

/// The entry's lines, fields and warnings; nothing for one unpacked from an archive whose bytes show
/// no game, which the mover drops.
fn tell(
    systems: &Systems,
    entry: &Entry,
    signed: &Signed,
    games: &mut Vec<Value>,
    listed: &mut HashMap<(Option<String>, String), String>,
    reply: &mut Reply,
) {
    let system = match signed.group {
        Group::System(id) => Some(id),
        Group::NeedsSystem => None,
        // `group_signed` never answers Unchecked.
        Group::NotAGame | Group::Unchecked => return,
    };
    let at = match entry.inner.as_str() {
        "" => entry.path.clone(),
        inner => format!("{}/{inner}", entry.path),
    };
    let primary = &entry.members[usize::from(entry.primary)];
    // Only a single file has a copier header (ADR-048 A23).
    let header = match entry.kind {
        EntryKind::File => systems.header_len(system.unwrap_or_default(), primary.size),
        _ => 0,
    };
    let size = primary.size - header;
    if size == 0 {
        reply.problems.push(Item::new(
            codes::ROM_EMPTY,
            at,
            format!("{} is empty, so its hash names no game.", primary.name),
        ));
        return;
    }
    let sha1 = entry.sha1_hex();
    // The import tells every copy; `dumps` takes a hash once.
    let key = (system.map(str::to_owned), sha1.clone());
    if let Some(first) = listed.get(&key) {
        reply.warnings.push(Item::new(
            codes::ROM_DUPLICATE,
            at,
            format!(
                "This has the same system and hash as {first}, which is in the list already; it is left out."
            ),
        ));
        return;
    }
    listed.insert(key, at.clone());
    let dump = format!("{{ \"sha1\": \"{sha1}\", \"size\": {size} }}");
    reply.text.push_str(&format!(
        "{at}: {}\n  system {}\n  sha1   {sha1}\n",
        entry.kind.as_str(),
        system.unwrap_or("not told by the file")
    ));
    if entry.kind != EntryKind::File {
        reply
            .text
            .push_str(&format!("  the hash is of {}\n", primary.name));
    }
    if header > 0 {
        reply.text.push_str(&format!(
            "  the hash is of the bytes after the {header}-byte copier header\n"
        ));
    }
    reply.text.push_str(&format!("  dumps  {dump}\n"));
    games.push(json!({
        "path": at,
        "kind": entry.kind.as_str(),
        "system": system,
        "sha1": sha1,
        "size": size,
        "header": header,
        "primary": primary.name,
    }));
    if system.is_none() {
        let why = match signed.conflict.as_slice() {
            [] => {
                "The file does not tell which system it is for; the console asks the player.".into()
            }
            ids => format!(
                "The file looks like one of several systems ({}); the console asks the player.",
                ids.join(", ")
            ),
        };
        reply
            .warnings
            .push(Item::new(codes::ROM_NO_SYSTEM, at.clone(), why));
    }
    let extension = ruya_ids::extension(&primary.name).unwrap_or_default();
    if PACKED.contains(&extension.as_str()) {
        reply.warnings.push(Item::new(
            codes::ROM_PACKED,
            at,
            format!(
                "This is the hash of the .{extension} file as it is, not of the disc in it: it \
                 matches no unpacked copy, and few other .{extension} files."
            ),
        ));
    }
}

/// `rom-hash`.
pub fn run(args: &[String], _ctx: &Context) -> Result<Reply, Stop> {
    let p = parse(args, &SPEC)?;
    rom_hash(Path::new(&p.positional[0]), MAX_SCRATCH)
}

/// The command for the file `path`, with `max_scratch` bytes of temporary files.
fn rom_hash(path: &Path, max_scratch: u64) -> Result<Reply, Stop> {
    let not_a_file = || {
        Stop::Usage(format!(
            "{} is not a file; rom-hash takes one ROM file, archive, cue, gdi or m3u",
            path.display()
        ))
    };
    let meta = std::fs::symlink_metadata(path).map_err(|e| Stop::io("cannot read", path, &e))?;
    let name = path.file_name().and_then(|n| n.to_str());
    let (false, Some(name)) = (meta.is_dir(), name) else {
        return Err(not_a_file());
    };
    let folder = match path.parent() {
        Some(p) if !p.as_os_str().is_empty() => p,
        _ => Path::new("."),
    };
    let systems = Systems::parse(IMAGE_SYSTEMS).map_err(Stop::Io)?;
    let drive = OneRom::new(folder, name).map_err(|e| Stop::io("cannot read", folder, &e))?;
    let mut stage = Scratch::new(name, max_scratch);
    let mut heard = Heard::default();
    let started = Instant::now();
    let ended = import::run(
        &drive,
        &systems,
        &Request::Import {
            wanted: Wanted::Every,
            leave_out: false,
        },
        &mut stage,
        &mut heard,
        &|| started.elapsed(),
    )
    .map_err(|e| Stop::io("cannot read", path, &e))?;
    let mut reply = Reply::default();
    let mut games = Vec::new();
    // Where each system and hash of `games` is.
    let mut listed = HashMap::new();
    if stage.full.get() {
        reply.problems.push(Item::new(
            codes::ROM_SCRATCH_FULL,
            name,
            format!(
                "The archive unpacks to more than {} MiB, the most rom-hash writes to the \
                 temporary folder. The console may still import it.",
                max_scratch >> 20
            ),
        ));
        reply.fields.insert("games".into(), Value::Array(games));
        return Ok(reply);
    }
    if let Ended::Failed(failure) = ended {
        return Err(Stop::IoAt {
            path: path.display().to_string(),
            message: format!("the import stopped: {failure}"),
        });
    }

    for (message, names) in &heard.messages {
        match message {
            Message::Problem {
                problem: Problem::Unreadable,
                path,
                ..
            } => {
                return Err(Stop::IoAt {
                    path: folder.join(path).display().to_string(),
                    message: "cannot read the file".into(),
                });
            }
            Message::Problem {
                problem,
                path,
                inner,
            } => {
                let at = match inner.as_str() {
                    "" => path.clone(),
                    inner => format!("{path}/{inner}"),
                };
                let mut why = format!("The console's import refuses this: {problem}");
                if !names.is_empty() {
                    why.push_str(&format!(" ({})", name_files(names)));
                }
                why.push('.');
                reply
                    .problems
                    .push(Item::new(codes::ROM_REFUSED, at, why).because(problem.as_str()));
            }
            Message::Entry(entry) => {
                let signed = sign(&systems, entry, &drive, &mut stage)
                    .map_err(|e| Stop::io("cannot read", path, &e))?;
                tell(
                    &systems,
                    entry,
                    &signed,
                    &mut games,
                    &mut listed,
                    &mut reply,
                );
            }
            _ => {}
        }
    }
    if games.is_empty() && reply.problems.is_empty() {
        reply.problems.push(Item::new(
            codes::ROM_NOT_A_GAME,
            name,
            "The console's import finds no game in this file.",
        ));
    }
    reply.fields.insert("games".into(), Value::Array(games));
    Ok(reply)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::zipw::{write_zip, Entry, FileSrc, Item, Options};

    /// An archive's files take the bound and no byte more; a loose file takes nothing.
    #[test]
    fn the_temporary_files_are_bounded() {
        let dir = tempfile::tempdir().unwrap();
        let entry = |name: &str, tag: u8| Entry {
            name: name.into(),
            item: Item::File {
                src: FileSrc::Bytes(vec![tag; 3000]),
                size: 3000,
                crc: None,
                executable: false,
            },
        };
        let zip = dir.path().join("Game.zip");
        let entries = vec![entry("a.nes", 1), entry("b.gb", 2)];
        write_zip(File::create(&zip).unwrap(), entries, Options::default()).unwrap();
        let codes = |path: &Path, max| -> Vec<String> {
            let reply = rom_hash(path, max).unwrap();
            assert!(reply.fields["games"].is_array());
            reply.problems.into_iter().map(|p| p.code).collect()
        };
        assert_eq!(codes(&zip, 6000), [""; 0]);
        assert_eq!(codes(&zip, 5999), ["rom.scratch_full"]);
        let loose = dir.path().join("a.nes");
        std::fs::write(&loose, vec![7; 3000]).unwrap();
        assert_eq!(codes(&loose, 0), [""; 0]);
    }

    /// The bytes of a removed file may be written again.
    #[test]
    fn a_removed_file_gives_its_bytes_back() {
        let mut stage = Scratch::new("Game.zip", 10);
        stage.create(1).unwrap().write_all(&[0; 8]).unwrap();
        assert!(stage.create(2).unwrap().write_all(&[0; 8]).is_err());
        assert!(stage.full.get());
        stage.remove(1).unwrap();
        assert_eq!(stage.left.get(), 10);
        stage.create(3).unwrap().write_all(&[0; 10]).unwrap();
    }

    /// The drive shows the named file, the files its descriptors name whatever their case, and
    /// nothing else of the folder.
    #[test]
    fn the_import_sees_the_named_file_and_its_set_only() {
        let dir = tempfile::tempdir().unwrap();
        let put = |name: &str, text: &str| std::fs::write(dir.path().join(name), text).unwrap();
        put("Game.m3u", "Disc 1.cue\nDisc 2.gdi\nDisc 3.chd\n");
        put(
            "Disc 1.cue",
            "FILE \"D1.BIN\" BINARY\n  TRACK 01 MODE1/2048\n",
        );
        put("Disc 2.gdi", "1\n1 0 4 2048 track01.bin 0\n");
        for name in [
            "d1.bin",
            "track01.bin",
            "Disc 3.chd",
            "other.bin",
            "Other.cue",
        ] {
            put(name, "x");
        }
        let shown = |name: &str| -> Vec<String> {
            let rom = OneRom::new(dir.path(), name).unwrap();
            rom.shown.into_iter().collect()
        };
        assert_eq!(shown("d1.bin"), ["d1.bin"]);
        assert_eq!(shown("Disc 1.cue"), ["Disc 1.cue", "d1.bin"]);
        assert_eq!(
            shown("Game.m3u"),
            [
                "Disc 1.cue",
                "Disc 2.gdi",
                "Disc 3.chd",
                "Game.m3u",
                "d1.bin",
                "track01.bin"
            ]
        );
    }
}
