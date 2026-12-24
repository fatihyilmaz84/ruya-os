//! The one reader of the GKeyFile subset RuyaOS files use (RUY-1050, ADR-043): `[Group]` headers,
//! `key=value` lines, `#` comment lines and blank lines. No locales (`Name[de]` is an ordinary key
//! name), no escapes, no continuation lines. Blanks are read as GKeyFile reads them (measured on
//! GLib 2 of the image): the ASCII ones before a line, around the `=` and after a header's `]` do
//! not count, every other one, at the end of a value too, belongs to the text. The reader refuses
//! what it cannot read exactly: a line that is none of the above, one with a NUL (GKeyFile cuts
//! the value there), a duplicate group or key, a text over its cap
//! (`MAX_BYTES`, unless the caller names another: [`Keyfile::parse_lenient_within`]).
//!
//! What a key means is the caller's: the app table refuses a key it does not know
//! (`Group::only_keys`), Flatpak metadata readers just ask for the keys they want.

use std::collections::HashMap;

/// The size cap of a keyfile text. Image tables and Flatpak metadata are far below it.
pub const MAX_BYTES: usize = 64 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KeyfileError {
    /// Larger than the cap it was read with, in bytes.
    TooLarge(usize),
    /// A line that is not a group, a `key=value`, a comment or blank (1-based line number).
    Syntax(usize),
    /// A `key=value` before any group header.
    KeyOutsideGroup(usize),
    DuplicateGroup(String),
    DuplicateKey(String, String),
}

impl std::fmt::Display for KeyfileError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            KeyfileError::TooLarge(cap) => write!(f, "larger than {cap} bytes"),
            KeyfileError::Syntax(n) => {
                write!(f, "line {n} is not a group, a key=value or a comment")
            }
            KeyfileError::KeyOutsideGroup(n) => write!(f, "line {n} is a key before any [group]"),
            KeyfileError::DuplicateGroup(g) => write!(f, "group [{g}] appears twice"),
            KeyfileError::DuplicateKey(g, k) => write!(f, "key {k} appears twice in [{g}]"),
        }
    }
}

impl std::error::Error for KeyfileError {}

/// One `[Group]`: its keys in file order, each found by its name through `index` (an app's own
/// metadata may hold thousands, so no reader walks the list for each).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Group {
    pub name: String,
    entries: Vec<(String, String)>,
    index: HashMap<String, usize>,
    repeated: bool,
}

impl Group {
    /// The value of `key`, if the group has it.
    pub fn get(&self, key: &str) -> Option<&str> {
        self.index.get(key).map(|at| self.entries[*at].1.as_str())
    }

    /// Whether the text names the group or a key in it more than once ([`Keyfile::parse_lenient`]).
    pub fn repeated(&self) -> bool {
        self.repeated
    }

    pub fn keys(&self) -> impl Iterator<Item = &str> {
        self.entries.iter().map(|(k, _)| k.as_str())
    }

    /// The first key that is not in `known`, for a table that refuses what it does not know.
    pub fn unknown_key(&self, known: &[&str]) -> Option<&str> {
        self.keys().find(|k| !known.contains(k))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Keyfile {
    groups: Vec<Group>,
    index: HashMap<String, usize>,
}

impl Keyfile {
    /// The strict reader, for files RuyaOS owns (the image's tables): a duplicate group or key is
    /// an error.
    pub fn parse(text: &str) -> Result<Keyfile, KeyfileError> {
        Self::read(text, true, MAX_BYTES)
    }

    /// GKeyFile's own reading, for files others write (Flatpak metadata, which `flatpak run`
    /// reads the same way): a repeated group merges into the first and the last value of a key
    /// wins. Lines that are no group, key or comment, and the size cap, are still errors.
    pub fn parse_lenient(text: &str) -> Result<Keyfile, KeyfileError> {
        Self::parse_lenient_within(text, MAX_BYTES)
    }

    /// [`Keyfile::parse_lenient`] for a file whose own cap is `cap` bytes.
    pub fn parse_lenient_within(text: &str, cap: usize) -> Result<Keyfile, KeyfileError> {
        Self::read(text, false, cap)
    }

    fn read(text: &str, strict: bool, cap: usize) -> Result<Keyfile, KeyfileError> {
        if text.len() > cap {
            return Err(KeyfileError::TooLarge(cap));
        }
        let mut groups: Vec<Group> = Vec::new();
        let mut names: HashMap<String, usize> = HashMap::new();
        // The index of the group the next keys belong to.
        let mut current: Option<usize> = None;
        for (index, raw) in text.lines().enumerate() {
            let number = index + 1;
            if raw.contains('\0') {
                return Err(KeyfileError::Syntax(number));
            }
            let line = raw.trim_start_matches(blank);
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            if let Some(rest) = line.strip_prefix('[') {
                let name = rest
                    .trim_end_matches([' ', '\t'])
                    .strip_suffix(']')
                    .filter(|n| !n.is_empty() && !n.contains(['[', ']']))
                    .ok_or(KeyfileError::Syntax(number))?;
                let known = names.get(name).copied();
                current = Some(match known {
                    Some(_) if strict => return Err(KeyfileError::DuplicateGroup(name.to_owned())),
                    Some(at) => {
                        groups[at].repeated = true;
                        at
                    }
                    None => {
                        names.insert(name.to_owned(), groups.len());
                        groups.push(Group {
                            name: name.to_owned(),
                            entries: Vec::new(),
                            index: HashMap::new(),
                            repeated: false,
                        });
                        groups.len() - 1
                    }
                });
                continue;
            }
            let (key, value) = line.split_once('=').ok_or(KeyfileError::Syntax(number))?;
            let key = key.trim_end_matches(blank);
            if key.is_empty() {
                return Err(KeyfileError::Syntax(number));
            }
            let at = current.ok_or(KeyfileError::KeyOutsideGroup(number))?;
            let group = &mut groups[at];
            let value = value.trim_start_matches(blank).to_owned();
            match group.index.get(key).copied() {
                Some(_) if strict => {
                    return Err(KeyfileError::DuplicateKey(
                        group.name.clone(),
                        key.to_owned(),
                    ))
                }
                Some(at) => {
                    group.entries[at].1 = value;
                    group.repeated = true;
                }
                None => {
                    group.index.insert(key.to_owned(), group.entries.len());
                    group.entries.push((key.to_owned(), value));
                }
            }
        }
        Ok(Keyfile {
            groups,
            index: names,
        })
    }

    pub fn group(&self, name: &str) -> Option<&Group> {
        self.index.get(name).map(|at| &self.groups[*at])
    }

    /// The value of `key` in `group`.
    pub fn get(&self, group: &str, key: &str) -> Option<&str> {
        self.group(group).and_then(|g| g.get(key))
    }

    pub fn groups(&self) -> &[Group] {
        &self.groups
    }
}

/// A blank GKeyFile skips (`g_ascii_isspace`).
fn blank(c: char) -> bool {
    c.is_ascii_whitespace()
}

/// The items of a keyfile list value (`a;!b;c;`) as GKeyFile splits it: at each `;` that no `\`
/// escapes, each item as the file spells it (escapes and blanks kept), empty ones left out. The one
/// list splitter of the services.
pub fn list_items(value: &str) -> Vec<&str> {
    let mut items = Vec::new();
    let mut start = 0;
    let mut chars = value.char_indices();
    while let Some((i, c)) = chars.next() {
        match c {
            '\\' => {
                chars.next();
            }
            ';' => {
                items.push(&value[start..i]);
                start = i + 1;
            }
            _ => {}
        }
    }
    items.push(&value[start..]);
    items.retain(|i| !i.is_empty());
    items
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn groups_keys_comments_and_blank_lines_are_read() {
        let kf = Keyfile::parse(
            "# top comment\n\n[App]\nargs = -a -b  \n# inside\nname[de]=Wert\n\n[Other]\nx=1=2\n",
        )
        .expect("parses");
        assert_eq!(kf.groups().len(), 2);
        // Blanks at the end of a value are the value's (GKeyFile).
        assert_eq!(kf.get("App", "args"), Some("-a -b  "));
        // No locales: the bracket is part of the key name.
        assert_eq!(kf.get("App", "name[de]"), Some("Wert"));
        // The first `=` splits.
        assert_eq!(kf.get("Other", "x"), Some("1=2"));
        assert_eq!(kf.get("App", "x"), None);
        assert!(kf.group("Missing").is_none());
        assert_eq!(kf.group("App").expect("group").keys().count(), 2);
        assert!(Keyfile::parse("").expect("empty").groups().is_empty());
    }

    /// Four times the keys or groups are about four times the work, not sixteen (each time the best
    /// of several, on the same machine).
    #[test]
    fn many_keys_and_groups_are_read_without_walking_them_for_each() {
        let best = |n: usize| {
            let keys: String = (0..n).map(|i| format!("k{i:x}=1\n")).collect();
            let groups: String = (0..n).map(|i| format!("[g{i:x}]\n")).collect();
            let text = format!("[G]\n{keys}{groups}");
            (0..7)
                .map(|_| {
                    let start = std::time::Instant::now();
                    let file = Keyfile::parse_lenient(&text).unwrap();
                    let group = file.group("G").unwrap();
                    assert!(group.keys().all(|k| group.get(k) == Some("1")));
                    assert!(file.groups().iter().all(|g| file.group(&g.name).is_some()));
                    start.elapsed()
                })
                .min()
                .unwrap()
        };
        let (one, four) = (best(1000), best(4000));
        assert!(four < one * 9, "{one:?} became {four:?}");
    }

    #[test]
    fn what_cannot_be_read_exactly_is_refused() {
        assert_eq!(
            Keyfile::parse("a=1\n"),
            Err(KeyfileError::KeyOutsideGroup(1))
        );
        assert_eq!(
            Keyfile::parse("[G]\nnonsense\n"),
            Err(KeyfileError::Syntax(2))
        );
        assert_eq!(Keyfile::parse("[G\n"), Err(KeyfileError::Syntax(1)));
        assert_eq!(Keyfile::parse("[]\n"), Err(KeyfileError::Syntax(1)));
        assert_eq!(Keyfile::parse("[G]\n=v\n"), Err(KeyfileError::Syntax(2)));
    }

    #[test]
    fn a_duplicate_key_or_group_is_refused() {
        assert_eq!(
            Keyfile::parse("[G]\na=1\na=2\n"),
            Err(KeyfileError::DuplicateKey("G".into(), "a".into()))
        );
        // The same key in two groups is fine.
        assert!(Keyfile::parse("[G]\na=1\n[H]\na=2\n").is_ok());
        assert_eq!(
            Keyfile::parse("[G]\n[G]\n"),
            Err(KeyfileError::DuplicateGroup("G".into()))
        );
    }

    #[test]
    fn the_lenient_reader_reads_as_gkeyfile_does() {
        let kf = Keyfile::parse_lenient("[G]\na=1\nb=x\na=2\n[H]\nc=3\n[G]\nd=4\na=5\n")
            .expect("parses");
        // The last value wins, a repeated group merges, the order of first appearance is kept.
        assert_eq!(kf.get("G", "a"), Some("5"));
        assert_eq!(kf.get("G", "b"), Some("x"));
        assert_eq!(kf.get("G", "d"), Some("4"));
        assert_eq!(kf.groups().len(), 2);
        assert_eq!(
            kf.groups().iter().map(Group::repeated).collect::<Vec<_>>(),
            [true, false]
        );
        assert_eq!(
            kf.group("G").expect("group").keys().collect::<Vec<_>>(),
            ["a", "b", "d"]
        );
        // The same text is refused by the strict reader.
        assert!(Keyfile::parse("[G]\na=1\na=2\n").is_err());
        assert!(Keyfile::parse("[G]\n[G]\n").is_err());
        // What GKeyFile also refuses stays refused, and so does the cap.
        assert_eq!(
            Keyfile::parse_lenient("[G]\nnonsense\n"),
            Err(KeyfileError::Syntax(2))
        );
        assert_eq!(
            Keyfile::parse_lenient("a=1\n"),
            Err(KeyfileError::KeyOutsideGroup(1))
        );
        let over = format!("[G]\nk={}\n", "x".repeat(MAX_BYTES));
        assert_eq!(
            Keyfile::parse_lenient(&over),
            Err(KeyfileError::TooLarge(MAX_BYTES))
        );
        assert!(Keyfile::parse_lenient_within(&over, over.len()).is_ok());
        assert_eq!(
            Keyfile::parse_lenient_within(&over, over.len() - 1),
            Err(KeyfileError::TooLarge(over.len() - 1))
        );
    }

    /// Each row as GLib read it on the Dell (`g_key_file_get_string_list`).
    #[test]
    fn blanks_are_read_as_gkeyfile_reads_them() {
        let read = |line: &str| -> Vec<String> {
            let text = format!("[G]\n{line}\n");
            let kf = Keyfile::parse_lenient(&text).expect("parses");
            let value = kf.get("G", "k").unwrap_or("");
            list_items(value).into_iter().map(str::to_owned).collect()
        };
        for (line, want) in [
            (
                "k=a ;b\t; c;\u{a0}d;e\u{a0};;x",
                vec!["a ", "b\t", " c", "\u{a0}d", "e\u{a0}", "x"],
            ),
            ("k=a;b ", vec!["a", "b "]),
            ("k=a;b \r", vec!["a", "b "]),
            ("k=a; ;b;", vec!["a", " ", "b"]),
            ("k= \ta;", vec!["a"]),
            ("k=\u{a0}a;", vec!["\u{a0}a"]),
            (" \tk \t=a;", vec!["a"]),
            // Another key, so it does not replace the first.
            ("k=a;\n\u{a0}k=b;", vec!["a"]),
            ("k\u{a0}=a;", vec![]),
            // Escapes stay as the file spells them.
            ("k=a\\s;b\\;c;", vec!["a\\s", "b\\;c"]),
        ] {
            assert_eq!(read(line), want, "{line:?}");
        }
        for (header, read) in [
            (" [G]", true),
            ("[G] \t", true),
            ("[G]\u{a0}", false),
            ("[G]x", false),
        ] {
            let text = format!("{header}\nk=a;\n");
            assert_eq!(Keyfile::parse_lenient(&text).is_ok(), read, "{header:?}");
        }
        assert_eq!(
            Keyfile::parse_lenient("[G]\nk=a;b\0c;d;\n"),
            Err(KeyfileError::Syntax(2))
        );
    }

    #[test]
    fn the_size_cap_is_enforced() {
        let at_cap = format!("[G]\nk={}\n", "x".repeat(MAX_BYTES - 7));
        assert_eq!(at_cap.len(), MAX_BYTES);
        assert!(Keyfile::parse(&at_cap).is_ok());
        let over = format!("{at_cap}#\n");
        assert_eq!(
            Keyfile::parse(&over),
            Err(KeyfileError::TooLarge(MAX_BYTES))
        );
    }

    #[test]
    fn unknown_keys_are_reported_for_a_table_that_refuses_them() {
        let kf = Keyfile::parse("[G]\na=1\nb=2\n").expect("parses");
        let g = kf.group("G").expect("group");
        assert_eq!(g.unknown_key(&["a", "b"]), None);
        assert_eq!(g.unknown_key(&["a"]), Some("b"));
    }
}
