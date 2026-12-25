//! The import helper's check of sets that lie on a drive already (ADR-048 A42.11): another console filed
//! them there, or this one before the location was removed. [`ask`] sends one request of at most
//! `wire::MAX_CHECK` sets with the descriptor of the console's folder on the drive alone, and [`hear`]
//! reads the answers. The job that asks, and files what was checked, is `check_job.rs`.
//!
//! **What an answer is worth.** The helper is an unprivileged process that has just read a hostile
//! drive. The wire takes only what an import could have sent (`wire::decode`: names, order, primary,
//! discs, counts); here an answer is of the set whose turn it is, once, and a single file's readings are
//! those of the headers this service finds for its size, so the entry can be made of it. The names and
//! sizes are the helper's word and the caller compares them with its own listing. A hash names a game
//! and proves nothing (A42.5).
//!
//! **What ends early costs one set.** The answers come in the request's order. When the helper ends,
//! breaks the wire or says nothing for `import::WAIT`, those that came stand, and the first set without
//! one (`sets[answers.len()]`) is the one it ended at: the caller names that set and asks again for the
//! ones after it. A refusal and `drive-unreadable` are about the request, not about that set.
//!
//! Cost: one connection, one `sendmsg`, one `recvmsg` per message (one per set, and at most one a second
//! while the helper reads). No lock is held.

use std::io;
use std::ops::ControlFlow;
use std::path::Path;

use ruya_romimport_wire::names::shown;
use ruya_romimport_wire::wire::{CheckSet, Checked, EntryKind, Message};
use ruya_romimport_wire::Problem;
use ruya_seqpacket::client::Exchange;
use ruya_systems::Systems;

use crate::import::{converse, Ending};
use crate::jobs::Control;

/// What the helper says of one set.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Answer {
    /// One game: its members in the order of an entry's, hashed.
    Game(Checked),
    /// Not to be filed: the first problem, and the file of its folder it is about as it may be shown
    /// (`""`: the folder itself).
    Refused { problem: Problem, name: String },
}

/// Told while the helper reads, at most once a second: the answers so far, and the bytes it has read. A
/// break ends the check there ([`Ending::Broken`]).
pub type Told<'a> = dyn FnMut(&[Answer], u64) -> ControlFlow<()> + 'a;

/// What a check brought.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Heard {
    /// The answers to the first sets of the request, in its order: all of them after [`Ending::Done`],
    /// otherwise fewer or as many.
    pub answers: Vec<Answer>,
    pub ending: Ending,
}

/// Ask the helper at `socket` for a check of `sets` in `home`, the console's folder on a drive, and hear
/// it out; `told` hears the answers so far ([`Told`]). A cancel of `control` ends the wait. The error is a
/// helper that is not reached: no set was looked at.
#[cfg(target_os = "linux")]
pub fn ask(
    socket: &Path,
    control: &Control,
    home: &ruya_fs::Dir,
    sets: Vec<CheckSet>,
    systems: &Systems,
    told: &mut Told<'_>,
) -> io::Result<Heard> {
    use std::os::fd::AsFd as _;
    let asked = sets.len();
    let request = ruya_romimport_wire::wire::Request::Check(sets);
    let conn = crate::import::ask_helper(socket, control, &request, &[home.as_fd()]);
    let heard = conn.map(|mut conn| hear(&mut conn, asked, systems, told));
    control.on_cancel(None);
    heard
}

/// Off Linux there is no helper to ask.
#[cfg(not(target_os = "linux"))]
pub fn ask(
    socket: &Path,
    _control: &Control,
    _home: &ruya_fs::Dir,
    _sets: Vec<CheckSet>,
    _systems: &Systems,
    _told: &mut Told<'_>,
) -> io::Result<Heard> {
    Err(crate::import::no_helper(socket))
}

/// Read the answers to a check of `asked` sets until the helper's side ends (module docs).
pub fn hear(
    conn: &mut dyn Exchange,
    asked: usize,
    systems: &Systems,
    told: &mut Told<'_>,
) -> Heard {
    let mut answers: Vec<Answer> = Vec::new();
    let broken = |why: &str| Some(Ending::Broken(format!("the reply broke the wire: {why}")));
    let ending = converse(conn, |msg| {
        let (set, answer) = match msg {
            Message::Progress { bytes, .. } => {
                let stopped = told(&answers, bytes).is_break();
                return stopped.then(|| Ending::Broken("the job ended it".to_owned()));
            }
            Message::Checked(checked) => {
                if !fits(&checked, systems) {
                    return broken("a file's readings are not of its headers");
                }
                (checked.set, Answer::Game(checked))
            }
            Message::CheckProblem(p) => {
                let name = shown(&p.name);
                let problem = p.problem;
                (p.set, Answer::Refused { problem, name })
            }
            Message::Done(_) if answers.len() == asked => return Some(Ending::Done),
            Message::Done(_) => return broken("a check ended before its last set"),
            _ => return broken("another request's message in a check"),
        };
        if usize::from(set) != answers.len() || answers.len() == asked {
            return broken("an answer is of another set than the next one");
        }
        answers.push(answer);
        None
    });
    let ending = match ending {
        // A check opens no archive.
        Ending::BadArchive(_) => Ending::Broken("an archive in a check".to_owned()),
        ending => ending,
    };
    Heard { answers, ending }
}

/// Whether a single file's readings are those an import makes of a file of its size (ADR-048 A37 point
/// 1); a set has none, which the wire holds it to.
fn fits(checked: &Checked, systems: &Systems) -> bool {
    match (checked.kind, checked.members.as_slice()) {
        (EntryKind::File, [file]) => {
            let headers = checked.readings.iter().map(|r| u64::from(r.header));
            headers.eq(systems.header_lens(file.size))
        }
        _ => true,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::import::tests::FakeConn;
    use ruya_romimport_wire::wire::{self, CheckProblem, CheckedMember, Done, Reading};
    use ruya_romimport_wire::{Failure, Refusal};

    /// The answer to the set `set`: a headered snes dump of two readings.
    fn game(set: u16) -> Checked {
        let reading = |(header, sha)| Reading {
            header,
            sha1: [sha; 20],
        };
        Checked {
            set,
            kind: EntryKind::File,
            primary: 0,
            discs: 1,
            members: vec![CheckedMember {
                name: "Game.sfc".into(),
                size: 1536,
                sha1: [1; 20],
            }],
            readings: [(0, 1), (512, 2)].map(reading).to_vec(),
        }
    }

    fn problem(set: u16, name: &str) -> Message {
        Message::CheckProblem(CheckProblem {
            set,
            problem: Problem::LinkOrDevice,
            name: name.into(),
        })
    }

    fn done() -> Message {
        Message::Done(Done::default())
    }

    fn systems() -> Systems {
        let snes =
            "[[system]]\nid = \"snes\"\nname = \"S\"\nlibretro = \"L\"\nextensions = [\"sfc\"]\n\
                    header = { size = 512, size_mod = 1024 }\n";
        Systems::parse(snes).expect("the test's systems")
    }

    /// The progress at which the test's listener ends the check.
    const ENDS_IT: u64 = 13;

    fn heard_of(asked: usize, messages: Vec<io::Result<Vec<u8>>>) -> (Heard, Vec<(usize, u64)>) {
        let mut told = Vec::new();
        let heard = hear(
            &mut FakeConn(messages.into()),
            asked,
            &systems(),
            &mut |answers, bytes| {
                told.push((answers.len(), bytes));
                match bytes {
                    ENDS_IT => ControlFlow::Break(()),
                    _ => ControlFlow::Continue(()),
                }
            },
        );
        (heard, told)
    }

    fn sent(messages: &[Message]) -> Vec<io::Result<Vec<u8>>> {
        messages.iter().map(|m| Ok(wire::encode(m))).collect()
    }

    #[test]
    fn each_set_gets_its_answer_and_the_progress_is_told() {
        let progress = |bytes| Message::Progress {
            files: 1,
            bytes,
            copied: bytes,
        };
        let messages = [
            progress(0),
            Message::Checked(game(0)),
            progress(1536),
            problem(1, "li\u{202e}nk\u{7}.nes"),
            Message::Checked(game(2)),
            done(),
        ];
        let (heard, told) = heard_of(3, sent(&messages));
        assert_eq!(heard.ending, Ending::Done);
        let refused = Answer::Refused {
            problem: Problem::LinkOrDevice,
            name: "li?nk?.nes".into(),
        };
        assert_eq!(
            heard.answers,
            [Answer::Game(game(0)), refused, Answer::Game(game(2))]
        );
        assert_eq!(told, [(0, 0), (1, 1536)]);
    }

    /// ADR-048 A42.11: whatever ends the helper at a set, the sets before it keep their answers, and the
    /// first one without an answer is that set.
    #[test]
    fn an_end_at_a_set_costs_that_set_alone() {
        let failed = Failure::DriveUnreadable;
        let bad_wire = |what: &str| Ending::Broken(format!("the reply broke the wire: {what}"));
        let mut lied = game(1);
        lied.readings.pop();
        let mut header = game(1);
        header.readings[1].header = 16;
        let archive = Message::Archive {
            path: "a.zip".into(),
        };
        let other = "an answer is of another set than the next one";
        let headers = "a file's readings are not of its headers";
        let import = "another request's message in a check";
        let cases: Vec<(io::Result<Vec<u8>>, Ending)> = vec![
            (
                Ok(Vec::new()),
                Ending::Broken("the connection ended without done or failed".into()),
            ),
            (
                Err(io::Error::new(io::ErrorKind::WouldBlock, "timed out")),
                Ending::Broken("timed out".into()),
            ),
            (Ok(vec![wire::VERSION, 99]), bad_wire("unknown kind")),
            (Ok(vec![5, 11]), bad_wire("unknown version")),
            (
                Ok(wire::encode(&Message::Failed(failed))),
                Ending::Failed(failed),
            ),
            (
                Ok(wire::encode(&Message::Refused(Refusal::NoSystems))),
                Ending::Refused(Refusal::NoSystems),
            ),
            (
                Ok(wire::encode(&archive)),
                Ending::Broken("an archive in a check".into()),
            ),
            (
                Ok(wire::encode(&done())),
                bad_wire("a check ended before its last set"),
            ),
            (Ok(wire::encode(&problem(0, ""))), bad_wire(other)),
            (Ok(wire::encode(&problem(2, ""))), bad_wire(other)),
            (Ok(wire::encode(&Message::Checked(lied))), bad_wire(headers)),
            (
                Ok(wire::encode(&Message::Checked(header))),
                bad_wire(headers),
            ),
            (
                Ok(wire::encode(&Message::ScanDone(wire::ScanDone::default()))),
                bad_wire(import),
            ),
        ];
        for (end, want) in cases {
            let mut messages = sent(&[Message::Checked(game(0))]);
            messages.push(end);
            let (heard, _) = heard_of(3, messages);
            assert_eq!(heard.ending, want);
            assert_eq!(heard.answers, [Answer::Game(game(0))], "{want:?}");
        }
    }

    /// The job ends a check whose answers it has no use for: what came stands, and nothing more is read.
    #[test]
    fn the_listener_can_end_it() {
        let progress = Message::Progress {
            files: 1,
            bytes: ENDS_IT,
            copied: ENDS_IT,
        };
        let messages = sent(&[Message::Checked(game(0)), progress, done()]);
        let (heard, told) = heard_of(1, messages);
        assert_eq!(heard.ending, Ending::Broken("the job ended it".into()));
        assert_eq!((heard.answers.len(), told), (1, vec![(1, ENDS_IT)]));
    }

    /// An answer past the last set is none, so a helper cannot make the list longer than the request.
    #[test]
    fn no_more_answers_are_taken_than_sets_were_asked() {
        let messages = sent(&[Message::Checked(game(0)), Message::Checked(game(1)), done()]);
        let (heard, _) = heard_of(1, messages);
        assert_eq!(heard.answers.len(), 1);
        assert!(matches!(heard.ending, Ending::Broken(_)));
    }
}
