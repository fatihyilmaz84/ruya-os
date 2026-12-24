//! The request of a run of `ruya-saves-agent`: one JSON object on standard input, written by `ruya-saves`. The
//! agent checks it as if a stranger had written it, so nothing in it can name a file: an app id, a game's name,
//! a version's opaque id.

use serde::{Deserialize, Serialize};

use ruya_flatpak::valid_session_app_id;

use crate::limits::MAX_NUMBER;
use crate::manifest::{Build, Reason};
use crate::names::{valid_game, version_number};

/// The longest request.
pub const MAX_REQUEST: u64 = 4_096;

/// One run's work.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "verb", rename_all = "kebab-case", deny_unknown_fields)]
pub enum Request {
    /// Every app of the profile with its games, slots and versions. Writes nothing.
    List {
        /// Apps that are not looked at (Steam: its folder is huge and its own cloud keeps its saves).
        #[serde(default)]
        skip: Vec<String>,
    },
    /// A version of every game of the app that changed after its newest one, or of the one named by
    /// `game` or `block`; then the count of §3.3.
    Version {
        app: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        game: Option<String>,
        #[serde(default)]
        block: bool,
        reason: Asked,
        /// The bytes all versions of this app may have. `ruya-saves` works it out, as this run does not see
        /// the other apps.
        room: u64,
        /// Whether the console's clock is synchronised: only then is anything cleared by its age.
        clock_trusted: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        app_version: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        commit: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        maker: Option<String>,
    },
    /// The player keeps a version, or no longer does.
    SetKept {
        app: String,
        version: String,
        kept: bool,
        clock_trusted: bool,
    },
    /// One version goes for good.
    DeleteVersion {
        app: String,
        version: String,
        clock_trusted: bool,
    },
    /// The count of §3.3, and then down to `room`.
    Trim {
        app: String,
        room: u64,
        clock_trusted: bool,
    },
}

/// The reasons that can be asked for; the others belong to a restore, a delete or a fresh start.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Asked {
    Played,
    Crashed,
    Found,
    Kept,
}

impl From<Asked> for Reason {
    fn from(asked: Asked) -> Reason {
        match asked {
            Asked::Played => Reason::Played,
            Asked::Crashed => Reason::Crashed,
            Asked::Found => Reason::Found,
            Asked::Kept => Reason::Kept,
        }
    }
}

impl Request {
    /// The request in `bytes`; `None` when anything about it is wrong.
    pub fn parse(bytes: &[u8]) -> Option<Request> {
        if bytes.len() as u64 > MAX_REQUEST {
            return None;
        }
        let request: Request = serde_json::from_slice(bytes).ok()?;
        request.is_valid().then_some(request)
    }

    /// The bytes the agent gets; `None` when it would refuse them.
    pub fn encode(&self) -> Option<String> {
        let text = serde_json::to_string(self).ok()?;
        (text.len() as u64 <= MAX_REQUEST && self.is_valid()).then_some(text)
    }

    /// The app it is about; a list is about all of them.
    pub fn app(&self) -> Option<&str> {
        match self {
            Request::List { .. } => None,
            Request::Version { app, .. }
            | Request::SetKept { app, .. }
            | Request::DeleteVersion { app, .. }
            | Request::Trim { app, .. } => Some(app),
        }
    }

    /// Whether the run may believe the console's clock. A list does not look at it.
    pub fn clock_trusted(&self) -> bool {
        match self {
            Request::List { .. } => false,
            Request::Version { clock_trusted, .. }
            | Request::SetKept { clock_trusted, .. }
            | Request::DeleteVersion { clock_trusted, .. }
            | Request::Trim { clock_trusted, .. } => *clock_trusted,
        }
    }

    fn is_valid(&self) -> bool {
        let fields = match self {
            Request::List { skip } => skip.iter().all(|id| valid_session_app_id(id)),
            Request::Version {
                game,
                block,
                reason,
                room,
                app_version,
                commit,
                maker,
                ..
            } => {
                let build = Build {
                    app_version: app_version.clone(),
                    commit: commit.clone(),
                    maker: maker.clone(),
                };
                let one = game.is_some() || *block;
                *room <= MAX_NUMBER
                    && build.is_valid()
                    && game.as_deref().is_none_or(valid_game)
                    && !(game.is_some() && *block)
                    && (one || *reason != Asked::Kept)
            }
            Request::SetKept { version, .. } | Request::DeleteVersion { version, .. } => {
                version_number(version).is_some()
            }
            Request::Trim { room, .. } => *room <= MAX_NUMBER,
        };
        fields && self.app().is_none_or(valid_session_app_id)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_flatpak::MAX_SESSION_APP_ID;

    fn refused(text: &str) {
        assert_eq!(Request::parse(text.as_bytes()), None, "{text}");
    }

    #[test]
    fn each_verb_is_read() {
        let id = "7-0123456789abcdef0123456789abcdef";
        let ok = [
            r#"{"verb":"list"}"#.to_owned(),
            r#"{"verb":"list","skip":["com.valvesoftware.Steam","play.org.example.game"]}"#.to_owned(),
            r#"{"verb":"version","app":"org.a.B","reason":"found","room":0,"clock_trusted":true}"#.to_owned(),
            r#"{"verb":"version","app":"org.a.B","reason":"played","room":0,"clock_trusted":true}"#.to_owned(),
            r#"{"verb":"version","app":"org.a.B","reason":"kept","block":true,"room":0,"clock_trusted":true}"#
                .to_owned(),
            format!(
                r#"{{"verb":"version","app":"org.a.B","game":"main","reason":"crashed","room":9,"clock_trusted":false,
                "app_version":"1.0","commit":"{}","maker":"image"}}"#,
                "a".repeat(64)
            ),
            format!(r#"{{"verb":"set-kept","app":"org.a.B","version":"{id}","kept":true,"clock_trusted":true}}"#),
            format!(r#"{{"verb":"delete-version","app":"org.a.B","version":"{id}","clock_trusted":true}}"#),
            r#"{"verb":"trim","app":"org.a.B","room":5,"clock_trusted":true}"#.to_owned(),
        ];
        for text in ok {
            let request = Request::parse(text.as_bytes());
            let request = request.unwrap_or_else(|| panic!("refused: {text}"));
            let app = (!matches!(request, Request::List { .. })).then_some("org.a.B");
            assert_eq!(request.app(), app);
            // What is written is what was read.
            let written = request.encode().expect("small");
            assert_eq!(Request::parse(written.as_bytes()), Some(request));
        }
    }

    #[test]
    fn a_request_that_would_be_refused_is_not_written() {
        // The longest app id: how many fit in one list is the app table's limit (08 §4.1).
        let id = |n: usize| format!("org.a.b{n:0>width$}", width = MAX_SESSION_APP_ID - 7);
        let list = |n| Request::List {
            skip: (0..n).map(id).collect(),
        };
        let fits = |n| list(n).encode().is_some();
        let most = (0..200).take_while(|n| fits(*n)).count() - 1;
        assert!((30..40).contains(&most), "{most}");
        let written = list(most).encode().expect("fits");
        assert_eq!(Request::parse(written.as_bytes()), Some(list(most)));
        refused(&serde_json::to_string(&list(most + 1)).expect("json"));
        let bad = Request::List {
            skip: vec!["../x".to_owned()],
        };
        assert_eq!(bad.encode(), None);
    }

    #[test]
    fn a_hostile_request_is_refused() {
        // Not one object, not JSON, too long.
        for text in ["", "[]", "null", "{", r#"{"verb":"list"}{"verb":"list"}"#] {
            refused(text);
        }
        refused(&format!(
            r#"{{"verb":"list"{}}}"#,
            " ".repeat(MAX_REQUEST as usize)
        ));
        // Verbs and keys that are not there, or twice.
        refused(r#"{"verb":"restore","app":"org.a.B"}"#);
        refused(r#"{"verb":"List"}"#);
        refused(r#"{"app":"org.a.B"}"#);
        refused(r#"{"verb":"list","path":"/etc"}"#);
        refused(r#"{"verb":"list","skip":["../x"]}"#);
        refused(r#"{"verb":"list","skip":"org.a.B"}"#);
        refused(r#"{"verb":"trim","app":"org.a.B","room":0,"clock_trusted":true,"path":"/etc"}"#);
        refused(r#"{"verb":"trim","app":"org.a.B","app":"org.a.C","room":0,"clock_trusted":true}"#);
        refused(r#"{"verb":"trim","verb":"list","app":"org.a.B","room":0,"clock_trusted":true}"#);
        refused(r#"{"verb":"trim","app":"org.a.B","clock_trusted":true}"#);
        // Without a word about the clock, or with one that is no yes or no.
        refused(r#"{"verb":"trim","app":"org.a.B","room":0}"#);
        refused(r#"{"verb":"trim","app":"org.a.B","room":0,"clock_trusted":1}"#);
        refused(r#"{"verb":"trim","app":"org.a.B","room":0,"clock_trusted":null}"#);
        // Ids that are paths, or too long.
        let long = format!("org.a.{}", "b".repeat(200));
        for app in [
            "../x",
            "/etc",
            "org.a.B/..",
            "org.a",
            "",
            "org.a.B\\u0000",
            &long,
        ] {
            refused(&format!(
                r#"{{"verb":"trim","app":"{app}","room":0,"clock_trusted":true}}"#
            ));
        }
        for version in [
            "..",
            "../../x",
            "",
            "0123456789abcdef0123456789abcdef",
            "7-0123456789ABCDEF0123456789ABCDEF",
            "07-0123456789abcdef0123456789abcdef",
            &long,
        ] {
            refused(&format!(
                r#"{{"verb":"delete-version","app":"org.a.B","version":"{version}","clock_trusted":true}}"#
            ));
        }
        let version = |more: &str| {
            format!(r#"{{"verb":"version","app":"org.a.B","room":0,"clock_trusted":true{more}}}"#)
        };
        for more in [
            "",
            r#","reason":"deleted""#,
            r#","reason":"before-restore""#,
            r#","reason":"kept""#,
            r#","reason":"played","game":"../main""#,
            r#","reason":"played","game":"""#,
            r#","reason":"played","game":"main","block":true"#,
            r#","reason":"played","commit":"abc""#,
            r#","reason":"played","maker":"a\nb""#,
            r#","reason":"played","app_version":"""#,
        ] {
            refused(&version(more));
        }
        assert!(Request::parse(version(r#","reason":"played""#).as_bytes()).is_some());
        refused(r#"{"verb":"trim","app":"org.a.B","room":-1,"clock_trusted":true}"#);
        refused(r#"{"verb":"trim","app":"org.a.B","room":9007199254740993,"clock_trusted":true}"#);
    }
}
