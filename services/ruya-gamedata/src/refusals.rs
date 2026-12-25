//! What an import or a scan refused, by name (ADR-048 A16 point 12, A21 points 3 and 4, A21.7
//! point 3): one place for a problem's exact name and reason, whoever found it ([`ProblemCode`]),
//! for the record that names the file it is about ([`NamedProblem`], GameData1.xml's ScanProblem),
//! and for the problems of one import job, counted and listed ([`Refusals`]).

use std::collections::BTreeMap;

use ruya_romimport_wire::names::shown;
use ruya_romimport_wire::Problem as HelperProblem;

use crate::check_job::Problem as CheckProblem;
use crate::mover::Problem as MoverProblem;
use crate::relocate::Problem as MoveProblem;

/// The problems a list names (A16 point 12, A21 point 4): all are counted.
pub const MAX_NAMED: usize = 16;
/// The bytes a problem's file or member name keeps: its last ones (A16 point 12).
pub const MAX_PROBLEM_NAME: usize = 255;

/// The exact name of a problem, the helper's, the mover's, a move's or a check's, and its reason (a word of
/// `ruya_romimport_wire::problem::REASONS`). A name two of them have is one code: a test holds
/// them to one reason.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ProblemCode {
    name: &'static str,
    reason: &'static str,
}

impl From<HelperProblem> for ProblemCode {
    fn from(p: HelperProblem) -> ProblemCode {
        ProblemCode {
            name: p.as_str(),
            reason: p.reason(),
        }
    }
}

impl From<MoverProblem> for ProblemCode {
    fn from(p: MoverProblem) -> ProblemCode {
        ProblemCode {
            name: p.code(),
            reason: p.reason(),
        }
    }
}

impl From<MoveProblem> for ProblemCode {
    fn from(p: MoveProblem) -> ProblemCode {
        ProblemCode {
            name: p.code(),
            reason: p.reason(),
        }
    }
}

impl From<CheckProblem> for ProblemCode {
    fn from(p: CheckProblem) -> ProblemCode {
        ProblemCode {
            name: p.code(),
            reason: p.reason(),
        }
    }
}

impl ProblemCode {
    /// The code named `name`; `None` for a name none of the four has.
    pub fn of(name: &str) -> Option<ProblemCode> {
        let helpers = HelperProblem::ALL.iter().map(|p| ProblemCode::from(*p));
        let movers = MoverProblem::ALL.iter().map(|p| ProblemCode::from(*p));
        let moves = MoveProblem::ALL.iter().map(|p| ProblemCode::from(*p));
        let checks = CheckProblem::ALL.iter().map(|p| ProblemCode::from(*p));
        let mut all = helpers.chain(movers).chain(moves).chain(checks);
        all.find(|c| c.name == name)
    }

    pub fn name(self) -> &'static str {
        self.name
    }

    pub fn reason(self) -> &'static str {
        self.reason
    }

    /// The game is there already: counted apart from the problems (A21.7 point 3).
    fn is_duplicate(self) -> bool {
        self == ProblemCode::from(MoverProblem::Duplicate)
    }
}

/// One problem and where it is (GameData1's ScanProblem record).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NamedProblem {
    pub code: ProblemCode,
    /// The file (or folder) on the drive, relative to its root.
    pub file: String,
    /// The entry of the archive `file` it is about; `""` for the file itself.
    pub member: String,
}

/// A name as a record keeps it: in the one shown form (the wire checks only a name's length), cut
/// to its last [`MAX_PROBLEM_NAME`] bytes.
fn kept(name: &str) -> String {
    tail(&shown(name), MAX_PROBLEM_NAME).to_owned()
}

impl NamedProblem {
    pub fn new(code: impl Into<ProblemCode>, file: &str, member: &str) -> NamedProblem {
        NamedProblem {
            code: code.into(),
            file: kept(file),
            member: kept(member),
        }
    }

    /// One written down before, when it keeps its rules: a known code, names as [`Self::new`]
    /// leaves them.
    pub fn read(code: &str, file: &str, member: &str) -> Option<NamedProblem> {
        let read = NamedProblem::new(ProblemCode::of(code)?, file, member);
        (read.file == file && read.member == member).then_some(read)
    }
}

/// `text` cut to its last `max` bytes at a character boundary (a path's end names the file).
fn tail(text: &str, max: usize) -> &str {
    let mut start = text.len().saturating_sub(max);
    while !text.is_char_boundary(start) {
        start += 1;
    }
    &text[start..]
}

/// Everything one import job refused, the helper's problems and the mover's: counted by code, and
/// the first [`MAX_NAMED`] named, the problems before the duplicates, each in the job's order
/// (A21.7 point 3). The two counts are disjoint and together everything refused.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Refusals {
    counts: BTreeMap<&'static str, u32>,
    named: Vec<NamedProblem>,
}

impl Refusals {
    /// One more refusal, the job's latest.
    pub fn add(&mut self, code: impl Into<ProblemCode>, file: &str, member: &str) {
        let code = code.into();
        let n = self.counts.entry(code.name).or_default();
        *n = n.saturating_add(1);
        // A problem goes before the duplicates, so it takes the place of the last one named.
        let at = if code.is_duplicate() {
            self.named.len()
        } else {
            self.problems_named()
        };
        if at < MAX_NAMED {
            self.named.insert(at, NamedProblem::new(code, file, member));
            self.named.truncate(MAX_NAMED);
        }
    }

    fn problems_named(&self) -> usize {
        self.named.partition_point(|p| !p.code.is_duplicate())
    }

    fn count(&self, duplicates: bool) -> u32 {
        let duplicate = ProblemCode::from(MoverProblem::Duplicate).name;
        self.counts
            .iter()
            .filter(|(name, _)| (**name == duplicate) == duplicates)
            .fold(0, |sum, (_, n)| sum.saturating_add(*n))
    }

    /// The games that were there already: in the collection, or earlier in the job.
    pub fn duplicates(&self) -> u32 {
        self.count(true)
    }

    /// Every other refusal.
    pub fn problems(&self) -> u32 {
        self.count(false)
    }

    /// How many of each code.
    pub fn counts(&self) -> &BTreeMap<&'static str, u32> {
        &self.counts
    }

    pub fn named(&self) -> &[NamedProblem] {
        &self.named
    }

    /// Refusals written down before, when they keep their rules: known codes, each counted at least
    /// once, and as many named as [`Self::add`] names of that many, in its order.
    pub fn read(counts: &BTreeMap<String, u32>, named: Vec<NamedProblem>) -> Option<Refusals> {
        let counts = counts
            .iter()
            .map(|(name, n)| {
                ProblemCode::of(name)
                    .filter(|_| *n > 0)
                    .map(|c| (c.name, *n))
            })
            .collect::<Option<BTreeMap<_, _>>>()?;
        let read = Refusals { counts, named };
        let problems = MAX_NAMED.min(read.problems() as usize);
        let duplicates = (MAX_NAMED - problems).min(read.duplicates() as usize);
        let in_order = read
            .named
            .iter()
            .enumerate()
            .all(|(at, p)| p.code.is_duplicate() == (at >= problems))
            && read.named.len() == problems + duplicates;
        let counted = |p: &NamedProblem| read.counts.contains_key(p.code.name);
        (in_order && read.named.iter().all(counted)).then_some(read)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_code_is_read_back_by_its_name() {
        for p in HelperProblem::ALL {
            assert_eq!(ProblemCode::of(p.as_str()), Some((*p).into()));
        }
        for p in MoverProblem::ALL {
            assert_eq!(ProblemCode::of(p.code()), Some((*p).into()));
        }
        for p in MoveProblem::ALL {
            assert_eq!(ProblemCode::of(p.code()), Some((*p).into()));
        }
        for p in CheckProblem::ALL {
            assert_eq!(ProblemCode::of(p.code()), Some((*p).into()));
        }
        assert_eq!(ProblemCode::of("helper-failed"), None);
        assert_eq!(ProblemCode::of(""), None);
    }

    #[test]
    fn a_name_keeps_its_last_bytes_whole_characters_only() {
        assert_eq!(tail("abc", MAX_PROBLEM_NAME), "abc");
        assert_eq!(
            tail(&"a".repeat(300), MAX_PROBLEM_NAME).len(),
            MAX_PROBLEM_NAME
        );
        let p = NamedProblem::new(HelperProblem::BadName, &"\u{e9}".repeat(145), "a\u{1b}b");
        assert_eq!((p.file.len(), p.member.as_str()), (254, "a?b"));
        assert_eq!(
            NamedProblem::read("bad-name", &p.file, &p.member),
            Some(p),
            "what was kept reads back"
        );
        for (code, file) in [
            ("nonsense", "a"),
            ("bad-name", "a\u{202e}b"),
            ("bad-name", &"a".repeat(MAX_PROBLEM_NAME + 1)),
        ] {
            assert_eq!(NamedProblem::read(code, file, ""), None, "{code} {file}");
        }
    }

    fn files(r: &Refusals) -> Vec<&str> {
        r.named().iter().map(|p| p.file.as_str()).collect()
    }

    /// A21.7 point 3: the problems are named before the duplicates, each in the job's order, 16 in
    /// all, and the counts stay whole and disjoint.
    #[test]
    fn problems_are_named_before_duplicates_and_all_are_counted() {
        let mut r = Refusals::default();
        r.add(MoverProblem::Duplicate, "d0", "");
        r.add(HelperProblem::BadArchive, "p0", "");
        r.add(MoverProblem::Duplicate, "d1", "");
        r.add(MoverProblem::HashMismatch, "p1", "");
        assert_eq!(files(&r), ["p0", "p1", "d0", "d1"]);
        assert_eq!((r.problems(), r.duplicates()), (2, 2));
        for n in 2..15 {
            r.add(HelperProblem::BadName, &format!("p{n}"), "");
        }
        assert_eq!(r.named().len(), MAX_NAMED);
        assert_eq!(files(&r)[14..], ["p14", "d0"], "the last duplicate went");
        for n in 15..17 {
            r.add(HelperProblem::BadName, &format!("p{n}"), "");
        }
        r.add(MoverProblem::Duplicate, "d2", "");
        assert_eq!((r.problems(), r.duplicates()), (17, 3));
        let want: Vec<String> = (0..MAX_NAMED).map(|n| format!("p{n}")).collect();
        assert_eq!(
            files(&r),
            want,
            "17 problems: the first 16 and no duplicate"
        );
    }

    /// What was written down reads back as it was; anything [`Refusals::add`] would not have left
    /// is refused.
    #[test]
    fn refusals_read_back_only_as_they_were_kept() {
        let owned = |r: &Refusals| -> BTreeMap<String, u32> {
            r.counts()
                .iter()
                .map(|(k, n)| ((*k).to_owned(), *n))
                .collect()
        };
        let mut r = Refusals::default();
        assert_eq!(
            Refusals::read(&owned(&r), Vec::new()),
            Some(Refusals::default())
        );
        r.add(MoverProblem::Duplicate, "d", "");
        r.add(MoverProblem::CopyFailed, "p", "in");
        let counts = owned(&r);
        let named = r.named().to_vec();
        assert_eq!(Refusals::read(&counts, named.clone()), Some(r));
        let refused = |counts: &BTreeMap<String, u32>, named: Vec<NamedProblem>, why: &str| {
            assert_eq!(Refusals::read(counts, named), None, "{why}");
        };
        let turned: Vec<NamedProblem> = named.iter().rev().cloned().collect();
        refused(&counts, turned, "a duplicate before a problem");
        refused(&counts, named[..1].to_vec(), "one named of two");
        refused(&counts, Vec::new(), "none named");
        let mut more = named.clone();
        more.push(named[1].clone());
        refused(&counts, more, "more named than counted");
        let other = NamedProblem::new(HelperProblem::BadName, "p", "");
        refused(
            &counts,
            vec![other, named[1].clone()],
            "a code that is not counted",
        );
        let mut unknown = counts.clone();
        unknown.insert("nonsense".into(), 1);
        refused(&unknown, named.clone(), "an unknown code");
        let mut none = counts.clone();
        none.insert("copy-failed".into(), 0);
        refused(&none, named, "a code counted 0 times");
    }
}
