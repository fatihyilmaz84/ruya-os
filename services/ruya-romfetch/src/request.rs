//! The request `ruya-gamedata` sends the helper (ADR-048 A14): one line, fixed and short.
//!
//! ```text
//! dat <system-id>\n
//! art <system-id> boxart|snap|title <title>\n
//! ```
//!
//! At most [`MAX_REQUEST`] bytes of UTF-8, single spaces, exactly one `\n` at the end. The system
//! id is `ruya_ids::valid_system_id` and must be one of `systems.toml`'s (through `ruya-systems`),
//! which gives its libretro name and dat set; a `dat` request also needs the set. The only free
//! string is the title, the rest of the line: `ruya_systems::display_text` within
//! [`crate::table::MAX_TITLE`] (not empty, no control character, no direction override). Its
//! characters ``&*/:`<>?\|`` become `_` and the rest is percent-encoded when the URL is built
//! ([`crate::url`]), never in the request.
//!
//! A refusal is a [`RequestError`], whose word is the helper's reply (RUY-1423).

use ruya_systems::{DatSet, System, Systems};

use crate::table::MAX_TITLE;
use crate::url::{art_url, dat_url, ArtKind};

/// The longest request, in bytes, with its `\n`.
pub const MAX_REQUEST: usize = 512;

/// A parsed request, with the system it names.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Request {
    /// The system's whole dat, of its set.
    Dat { system: System, set: DatSet },
    /// One thumbnail of a matched title.
    Art {
        system: System,
        kind: ArtKind,
        title: String,
    },
}

/// Why a request is refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RequestError {
    /// Off the grammar: over the cap, not UTF-8, no `\n` at the end or one inside, an unknown
    /// verb or art kind, a system id outside its grammar, a missing or extra word.
    BadRequest,
    /// A system id systems.toml does not name.
    UnknownSystem,
    /// A `dat` request for a system without a dat set.
    NoDat,
    /// A title that is empty, too long or not plain text.
    BadTitle,
}

impl RequestError {
    /// The word of the helper's reply.
    pub fn as_str(self) -> &'static str {
        match self {
            RequestError::BadRequest => "bad-request",
            RequestError::UnknownSystem => "unknown-system",
            RequestError::NoDat => "no-dat",
            RequestError::BadTitle => "bad-title",
        }
    }
}

impl std::fmt::Display for RequestError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.as_str())
    }
}

impl std::error::Error for RequestError {}

/// The system of an id, or why not.
fn system(id: &str, systems: &Systems) -> Result<System, RequestError> {
    if !ruya_ids::valid_system_id(id) {
        return Err(RequestError::BadRequest);
    }
    systems.get(id).cloned().ok_or(RequestError::UnknownSystem)
}

impl Request {
    /// The request of one line (its `\n` included).
    pub fn parse(bytes: &[u8], systems: &Systems) -> Result<Request, RequestError> {
        if bytes.len() > MAX_REQUEST {
            return Err(RequestError::BadRequest);
        }
        let line = bytes.strip_suffix(b"\n").ok_or(RequestError::BadRequest)?;
        let line = std::str::from_utf8(line).map_err(|_| RequestError::BadRequest)?;
        if line.contains('\n') {
            return Err(RequestError::BadRequest);
        }
        let (verb, rest) = line.split_once(' ').ok_or(RequestError::BadRequest)?;
        match verb {
            "dat" => {
                let system = system(rest, systems)?;
                let set = system.dat.ok_or(RequestError::NoDat)?;
                Ok(Request::Dat { system, set })
            }
            "art" => {
                let (id, rest) = rest.split_once(' ').ok_or(RequestError::BadRequest)?;
                let (kind, title) = rest.split_once(' ').ok_or(RequestError::BadRequest)?;
                let system = system(id, systems)?;
                let kind = ArtKind::from_word(kind).ok_or(RequestError::BadRequest)?;
                if !ruya_systems::display_text(title, MAX_TITLE) {
                    return Err(RequestError::BadTitle);
                }
                Ok(Request::Art {
                    system,
                    kind,
                    title: title.to_owned(),
                })
            }
            _ => Err(RequestError::BadRequest),
        }
    }

    /// The request's line, which [`Request::parse`] reads back.
    pub fn line(&self) -> String {
        match self {
            Request::Dat { system, .. } => format!("dat {}\n", system.id),
            Request::Art {
                system,
                kind,
                title,
            } => format!("art {} {} {title}\n", system.id, kind.as_str()),
        }
    }

    /// The URL to fetch.
    pub fn url(&self) -> String {
        match self {
            Request::Dat { system, set } => dat_url(&system.libretro, *set),
            Request::Art {
                system,
                kind,
                title,
            } => art_url(&system.libretro, *kind, title),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn systems() -> Systems {
        Systems::parse(
            r#"
[[system]]
id = "nes"
name = "Nintendo Entertainment System"
libretro = "Nintendo - Nintendo Entertainment System"
dat = "no-intro"

[[system]]
id = "psx"
name = "PlayStation"
libretro = "Sony - PlayStation"
dat = "redump"

[[system]]
id = "chip8"
name = "CHIP-8"
libretro = "CHIP-8"
"#,
        )
        .unwrap()
    }

    fn parse(line: &str) -> Result<Request, RequestError> {
        Request::parse(line.as_bytes(), &systems())
    }

    #[test]
    fn a_dat_request_names_its_system_and_url() {
        let r = parse("dat psx\n").unwrap();
        assert!(matches!(&r, Request::Dat { system, set: DatSet::Redump } if system.id == "psx"));
        assert_eq!(
            r.url(),
            "https://raw.githubusercontent.com/libretro/libretro-database/master/metadat/redump/Sony%20-%20PlayStation.dat"
        );
        assert_eq!(r.line(), "dat psx\n");
    }

    #[test]
    fn an_art_request_keeps_its_title_and_builds_its_url() {
        let r = parse("art nes boxart Advanced Dungeons & Dragons - DragonStrike (USA)\n").unwrap();
        let Request::Art { kind, title, .. } = &r else {
            panic!("{r:?}");
        };
        assert_eq!(*kind, ArtKind::Boxart);
        assert_eq!(title, "Advanced Dungeons & Dragons - DragonStrike (USA)");
        assert_eq!(
            r.url(),
            "https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Nintendo_Entertainment_System/master/Named_Boxarts/Advanced%20Dungeons%20_%20Dragons%20-%20DragonStrike%20%28USA%29.png"
        );
        assert_eq!(Request::parse(r.line().as_bytes(), &systems()), Ok(r));
        // Every kind, and a title with spaces at its ends and inside.
        for kind in ArtKind::ALL {
            let line = format!("art psx {}  Two  spaces \n", kind.as_str());
            let r = parse(&line).unwrap();
            assert_eq!(r.line(), line);
        }
    }

    #[test]
    fn an_unknown_system_is_refused() {
        assert_eq!(parse("dat n64\n"), Err(RequestError::UnknownSystem));
        assert_eq!(parse("art n64 snap T\n"), Err(RequestError::UnknownSystem));
        // Outside the id grammar, or reserved: off the grammar, not an unknown system.
        for id in ["NES", "all", "manage", "a-b", "", "../nes"] {
            assert_eq!(
                parse(&format!("dat {id}\n")),
                Err(RequestError::BadRequest),
                "{id}"
            );
        }
        // A system without a dat set has no dat, but its art is fetched.
        assert_eq!(parse("dat chip8\n"), Err(RequestError::NoDat));
        assert!(parse("art chip8 title Pong\n").is_ok());
    }

    #[test]
    fn an_over_long_title_or_request_is_refused() {
        let at_cap = "t".repeat(MAX_TITLE);
        assert!(parse(&format!("art nes snap {at_cap}\n")).is_ok());
        assert_eq!(
            parse(&format!("art nes snap {at_cap}t\n")),
            Err(RequestError::BadTitle)
        );
        // A multi-byte title counts bytes: 121 two-byte characters are 242 bytes.
        assert_eq!(
            parse(&format!("art nes snap {}\n", "\u{e9}".repeat(121))),
            Err(RequestError::BadTitle)
        );
        let huge = format!("art nes snap {}\n", "t".repeat(MAX_REQUEST));
        assert_eq!(parse(&huge), Err(RequestError::BadRequest));
    }

    #[test]
    fn control_characters_are_refused() {
        for title in [
            "a\u{7}b",
            "a\tb",
            "a\rb",
            "a\u{1b}[2Jb",
            "a\u{202e}b",
            "a\u{2066}b",
            "a\u{85}b",
        ] {
            assert_eq!(
                parse(&format!("art nes boxart {title}\n")),
                Err(RequestError::BadTitle),
                "{title:?}"
            );
        }
        // A second line, a missing or doubled `\n`, a NUL and bytes that are not UTF-8.
        for line in [
            "art nes boxart a\nb\n",
            "art nes boxart a",
            "dat nes",
            "dat nes\n\n",
            "dat nes\r\n",
        ] {
            assert_eq!(parse(line), Err(RequestError::BadRequest), "{line:?}");
        }
        assert_eq!(parse("art nes boxart a\0b\n"), Err(RequestError::BadTitle));
        assert_eq!(
            Request::parse(b"art nes boxart \xff\n", &systems()),
            Err(RequestError::BadRequest)
        );
    }

    /// A title with path separators stays one file name in one path segment.
    #[test]
    fn a_title_with_path_separators_stays_in_its_segment() {
        let r = parse("art nes title ../../a/b\\c:d\n").unwrap();
        assert_eq!(
            r.url(),
            "https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Nintendo_Entertainment_System/master/Named_Titles/.._.._a_b_c_d.png"
        );
        for title in ["/", "..", "a/b", "C:\\x"] {
            let url = parse(&format!("art nes title {title}\n")).unwrap().url();
            let file = url.rsplit_once("/Named_Titles/").unwrap().1;
            assert!(!file.contains(['/', '\\']), "{file}");
        }
    }

    #[test]
    fn what_is_off_the_grammar_is_refused() {
        for line in [
            "",
            "\n",
            "dat\n",
            "dat \n",
            "DAT nes\n",
            "dat  nes\n",
            "dat nes extra\n",
            "art nes\n",
            "art nes boxart\n",
            "art nes cover T\n",
            "art nes Boxart T\n",
            "art  nes boxart T\n",
            "fetch nes\n",
        ] {
            assert_eq!(parse(line), Err(RequestError::BadRequest), "{line:?}");
        }
        // An empty title (the separator is there, the title is not).
        assert_eq!(parse("art nes boxart \n"), Err(RequestError::BadTitle));
        assert_eq!(RequestError::BadRequest.as_str(), "bad-request");
        assert_eq!(RequestError::UnknownSystem.to_string(), "unknown-system");
        assert_eq!(RequestError::NoDat.as_str(), "no-dat");
        assert_eq!(RequestError::BadTitle.as_str(), "bad-title");
    }
}
