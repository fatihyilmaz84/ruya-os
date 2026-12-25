//! A check (ADR-048 A42.11): the sets another console, or this one before, filed on a drive are looked
//! at where they are, so that `ruya-gamedata` can take them into its index under their own ids. The
//! drive here is the console's folder on it (`ruya_ids::LOCATION_HOME`), the only descriptor a check
//! gets; nothing is staged, written or unpacked.
//!
//! For each set of the request, in its order, exactly one answer:
//! 1. **List** `<folder>/<id>/` (`ruya_fs::walk`, one level, at most [`MAX_SET_FOLDER_NAMES`] names in
//!    [`CHECK_LIST_TIME`]). The folder is one of the drive itself, and holds files alone: a folder in it
//!    is `not-one-game`, a link, a device or another mount `link-or-device` (a bind mount of the drive
//!    itself shows only when a file in it is opened), a name an import refuses its problem. A hidden file
//!    is passed over, as an import does (`._Game.nes`).
//! 2. **Recognise** it as an import does ([`crate::sets`], through the import's own steps): a descriptor
//!    that is no whole set is that problem. An archive is not opened and is no member, as in an import.
//!    What is left must be one game by `Systems::group`, whose `Unchecked` is taken: the folder names the
//!    system, so no signature is read. A file that is no game by its name and that no set names (a save)
//!    stays beside it; no game or more than one is `not-one-game`. So a `README.md` (a Mega Drive game by
//!    its name) beside a game refuses the set, where an import leaves that file out by its bytes.
//! 3. **Hash** the members, each whole; a single file also after every copier header its length can have
//!    (`Systems::header_lens`), so that the entry gets the readings an import gives it. A file that is
//!    not as long as it was listed, or cannot be read, is `unreadable`; a descriptor that is not what was
//!    recognised, `set-bad`.
//!
//! The first problem is the set's answer, and the next set is looked at. `progress` comes as the bytes
//! are read, at most once a second.
//!
//! Cost of a set: two `stat`s and one listing, one `stat` per name, one open per file (two for a
//! descriptor), and its members read once.

use std::io::{self, Read};
use std::sync::atomic::AtomicBool;
use std::time::Duration;

use ruya_fs::walk::{self, walk_every_name, DirSource};
use ruya_fs::{Kind, NotFollowed, OtherMount};
use ruya_ids::MAX_SET_FOLDER_NAMES;
use ruya_systems::{Group, Systems};

use crate::digest::{self, Readings};
use crate::import::{
    descriptor_text, journal_problem, recognised, shapes, Drive, Ended, Found, Meter, Sink,
};
use crate::limits::{Limits, CHECK_LIST_TIME};
use crate::names::{self, archive_kind, shown, Names};
use crate::problem::{Failure, Problem};
use crate::sets::{set_kind, ItemKind};
use crate::stage::{copy, CopyError, Halt};
use crate::wire::{
    CheckProblem, CheckSet, Checked, CheckedMember, Done, EntryKind, Message, Reading,
};

/// Why a set got no `checked`.
enum Stop {
    /// Its problem, and the name in its folder it is about (`""`: the folder).
    Refused(Problem, String),
    /// The connection is gone.
    Gone(io::Error),
}

fn refused<T>(problem: Problem, name: &str) -> Result<T, Stop> {
    Err(Stop::Refused(problem, name.to_owned()))
}

/// What a file that did not open is: behind a link or on another mount, or not readable.
fn not_opened(e: &io::Error) -> Problem {
    match NotFollowed::is(e) || OtherMount::of(e).is_some() {
        true => Problem::LinkOrDevice,
        false => Problem::Unreadable,
    }
}

/// The check as it runs.
struct Check<'a, D> {
    drive: &'a D,
    systems: &'a Systems,
    limits: Limits,
    sink: &'a mut dyn Sink,
    now: &'a dyn Fn() -> Duration,
    meter: Meter,
    done: Done,
}

/// Answers every one of `sets` and sends `done`, or `failed` when the folder is not there at all; the
/// error is a connection that went away.
pub(crate) fn run<D: Drive>(
    drive: &D,
    systems: &Systems,
    sets: &[CheckSet],
    sink: &mut dyn Sink,
    now: &dyn Fn() -> Duration,
    limits: Limits,
) -> io::Result<Ended> {
    let mut check = Check {
        drive,
        systems,
        limits,
        sink,
        now,
        meter: Meter::default(),
        done: Done::default(),
    };
    let ended = match drive.stat(DirSource::ROOT) {
        Ok(root) if root.kind == Kind::Dir => {
            for (n, set) in (0..).zip(sets) {
                check.answer(n, set, root.dev)?;
            }
            Ended::Checked(Done {
                bytes: check.meter.copied,
                ..check.done
            })
        }
        _ => Ended::Failed(Failure::DriveUnreadable),
    };
    check.sink.send(&ended.message())?;
    Ok(ended)
}

impl<D: Drive> Check<'_, D> {
    fn answer(&mut self, n: u16, set: &CheckSet, dev: u64) -> io::Result<()> {
        self.meter.tell(self.sink, (self.now)())?;
        let folder = walk::join(&set.folder, &set.id);
        let answer = match self.set(n, set, &folder, dev) {
            Ok(checked) => {
                self.done.entries += 1;
                Message::Checked(checked)
            }
            Err(Stop::Refused(problem, name)) => {
                self.done.problems += 1;
                let path = match name.as_str() {
                    "" => folder,
                    name => shown(&walk::join(&folder, name)),
                };
                journal_problem(self.sink, self.done.problems, problem, (&path, ""), "");
                Message::CheckProblem(CheckProblem {
                    set: n,
                    problem,
                    name: shown(&name),
                })
            }
            Err(Stop::Gone(e)) => return Err(e),
        };
        self.sink.send(&answer)
    }

    /// The set `asked` for, in `folder`; `dev` is the device of the location's folder.
    fn set(&mut self, n: u16, asked: &CheckSet, folder: &str, dev: u64) -> Result<Checked, Stop> {
        match self.drive.stat(folder) {
            Ok(meta) if meta.kind == Kind::Dir && meta.dev == dev => {}
            Ok(meta) if meta.kind == Kind::File => return refused(Problem::NotOneGame, ""),
            Ok(_) => return refused(Problem::LinkOrDevice, ""),
            // Nothing there, or its system's folder is none and was not entered.
            Err(_) => match self.drive.stat(&asked.folder).map(|system| system.kind) {
                Ok(Kind::Link | Kind::Other) => return refused(Problem::LinkOrDevice, ""),
                _ => return refused(Problem::Unreadable, ""),
            },
        }
        let (mut found, archives) = self.list(folder)?;
        self.read_descriptors(folder, &mut found)?;
        let known = recognised(&found);
        // A descriptor of nothing is no game (A20 point 5), so it is beside the game.
        let bad = known.problems.iter().find(|(_, p)| *p != Problem::SetEmpty);
        if let Some(&(i, problem)) = bad {
            return refused(problem, &found[i].name);
        }
        let mut games = shapes(known, &found);
        games.retain(|shape| {
            let (descriptor, primary) = shape.named(&found);
            self.systems.group(descriptor, primary) != Group::NotAGame
        });
        let [game] = games.as_slice() else {
            return refused(Problem::NotOneGame, "");
        };
        let too_large = |&&i: &&usize| found[i].size > self.limits.member_bytes;
        if let Some(&i) = game.members.iter().find(too_large) {
            return refused(Problem::MemberTooLarge, &found[i].name);
        }
        let mut members = Vec::with_capacity(game.members.len());
        let mut readings = Vec::new();
        for &i in &game.members {
            let file = &found[i];
            let headers = match game.kind {
                // Below `ruya_systems::MAX_HEADER_MOD`: each fits.
                EntryKind::File => {
                    let lens = self.systems.header_lens(file.size);
                    lens.into_iter().map(|len| len as u32).collect()
                }
                EntryKind::Cue | EntryKind::Gdi | EntryKind::M3u => vec![0],
            };
            let read = self.hash(folder, file, headers)?;
            let Some(whole) = read.first() else {
                return refused(Problem::Unreadable, &file.name);
            };
            if let Some(Ok(text)) = &file.text {
                if digest::of(text).sha1 != whole.sha1 {
                    // It changed since it was recognised.
                    return refused(Problem::SetBad, &file.name);
                }
            }
            members.push(CheckedMember {
                name: file.name.clone(),
                size: file.size,
                sha1: whole.sha1,
            });
            if game.kind == EntryKind::File {
                readings = read;
            }
        }
        let beside = found.len() - members.len() + archives;
        self.done.not_games = self.done.not_games.saturating_add(beside as u32);
        Ok(Checked {
            set: n,
            kind: game.kind,
            // At most MAX_MEMBERS (a set has no more members, each disc one of them).
            primary: game.primary as u16,
            discs: game.discs as u16,
            members,
            readings,
        })
    }

    /// Step 1: the files of `folder` that an import would look at, in name order, and how many archives
    /// were left out.
    fn list(&mut self, folder: &str) -> Result<(Vec<Found>, usize), Stop> {
        let limits = walk::Limits {
            depth: 0,
            entries: MAX_SET_FOLDER_NAMES,
            time: CHECK_LIST_TIME,
        };
        let mut names: Vec<(String, Kind, u64)> = Vec::new();
        let walked = walk_every_name(
            self.drive,
            self.now,
            folder,
            &limits,
            &AtomicBool::new(false),
            &mut |rel, meta| names.push((rel.join("/"), meta.kind, meta.size)),
        );
        let Ok(outcome) = walked else {
            return refused(Problem::Unreadable, "");
        };
        self.done.walked = self.done.walked.saturating_add(names.len() as u32);
        names.sort_by(|a, b| a.0.cmp(&b.0));
        let mut found = Vec::with_capacity(names.len());
        let mut archives = 0;
        for (name, kind, size) in &names {
            if *kind == Kind::Dir {
                return refused(Problem::NotOneGame, name);
            }
            match names::check(&[name]) {
                Ok(Names::Hidden) => continue,
                Ok(Names::Plain) => {}
                Err(problem) => return refused(problem, name),
            }
            match kind {
                Kind::File if archive_kind(name).is_some() => archives += 1,
                Kind::File => found.push(Found::new(name, ItemKind::File, *size)),
                Kind::Dir | Kind::Link | Kind::Other => {
                    return refused(Problem::LinkOrDevice, name)
                }
            }
        }
        // Not listed whole: nobody knows what else is there.
        match outcome.partial {
            true if names.len() >= MAX_SET_FOLDER_NAMES => refused(Problem::TooManyFiles, ""),
            true => refused(Problem::WalkIncomplete, ""),
            false => Ok((found, archives)),
        }
    }

    /// The bytes of each descriptor, within the budget of one set.
    fn read_descriptors(&mut self, folder: &str, found: &mut [Found]) -> Result<(), Stop> {
        let mut left = self.limits.descriptor_text;
        for f in found.iter_mut().filter(|f| set_kind(&f.name).is_some()) {
            let mut file = match self.drive.open(&walk::join(folder, &f.name)) {
                Ok(file) => file,
                Err(e) => return refused(not_opened(&e), &f.name),
            };
            let Ok(text) = descriptor_text(&mut file, left, &mut |_, _| Ok(())) else {
                return refused(Problem::Unreadable, &f.name);
            };
            left -= text.as_ref().map_or(0, |t| t.len() as u64);
            f.text = Some(text);
        }
        Ok(())
    }

    /// Step 3 for one file: its hash after each of `headers`.
    fn hash(
        &mut self,
        folder: &str,
        file: &Found,
        headers: Vec<u32>,
    ) -> Result<Vec<Reading>, Stop> {
        let src = match self.drive.open(&walk::join(folder, &file.name)) {
            Ok(src) => src,
            Err(e) => return refused(not_opened(&e), &file.name),
        };
        let mut hashes = Readings::after(headers);
        let (meter, sink, now) = (&mut self.meter, &mut *self.sink, self.now);
        let before = meter.copied;
        let read = copy(
            // One byte more tells that the file is longer than it was.
            &mut src.take(file.size.saturating_add(1)),
            &mut io::sink(),
            &mut |piece| hashes.update(piece),
            &mut |read, next| {
                meter.copied = before.saturating_add(read).saturating_add(next);
                meter.open = meter.copied;
                meter.tell(sink, now()).map_err(Halt::Gone)
            },
        );
        match read {
            Ok(read) if read == file.size => {
                self.meter.files += 1;
                Ok(hashes.finish())
            }
            Err(CopyError::Halt(Halt::Gone(e))) => Err(Stop::Gone(e)),
            _ => refused(Problem::Unreadable, &file.name),
        }
    }
}
