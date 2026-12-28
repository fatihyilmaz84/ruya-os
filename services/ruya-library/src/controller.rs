//! Which controller a game sees (RUY-2340, 03 "Library"; Library1 `GetControllerChoice`): pads that
//! match the players' controllers, or Xbox 360 pads. [`decide`] is the one rule: the player's choice
//! (`choices.rs`), then the package's hint, then the kind of game ([`app_of`]). Pure: ruya-library
//! says what the next launch gives; the shell passes it to the input service, which makes the pads.

use ruya_flatpak::{installation_for, Installation, STEAM_APP_ID};

use crate::catalog::{Item, Kind};
use crate::choices::{flatpak_app, Status};
use crate::play::PlayInfo;

/// The choice of a profile that leaves it to the console (Library1); it is never stored.
const AUTO: &str = "auto";

/// The launchers of Windows games: what they start cannot be told, so their games count as Windows
/// games.
const WINDOWS_LAUNCHERS: [&str; 3] = [
    "com.heroicgameslauncher.hgl",
    "net.lutris.Lutris",
    "com.usebottles.bottles",
];

/// The pads a game sees, in the words of Library1 and of play.json's `controller_pads`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Pads {
    /// Like the controller in the player's hand.
    Match,
    /// Xbox 360 pads.
    Xbox,
}

impl Pads {
    pub fn as_str(self) -> &'static str {
        match self {
            Pads::Match => "match",
            Pads::Xbox => "xbox",
        }
    }

    pub fn parse(word: &str) -> Option<Pads> {
        [Pads::Match, Pads::Xbox]
            .into_iter()
            .find(|pads| pads.as_str() == word)
    }
}

/// The word of a profile's choice; `None`: the console decides.
pub fn choice_word(choice: Option<Pads>) -> &'static str {
    choice.map_or(AUTO, Pads::as_str)
}

/// The choice `word` is; `Invalid` for any other word.
pub fn parse_choice(word: &str) -> Result<Option<Pads>, Status> {
    if word == AUTO {
        return Ok(None);
    }
    Pads::parse(word).map(Some).ok_or(Status::Invalid)
}

/// The kinds of game that have a choice.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GameKind {
    /// A Flatpak game, or a `.play` that runs on Linux itself.
    Linux,
    /// A `.play` for Wine or Proton, or for a runner this version does not know.
    Windows,
    /// It plays ROMs or games of another console (`Item::emulator`, or it declares `systems`); its
    /// stored bindings may name the pad they were made with.
    Emulator,
    /// One of [`WINDOWS_LAUNCHERS`].
    WindowsLauncher,
}

impl GameKind {
    /// It is a Windows game, or starts them: XInput shows it an Xbox pad whatever its pads are.
    pub fn is_windows(self) -> bool {
        matches!(self, GameKind::Windows | GameKind::WindowsLauncher)
    }

    /// What the console gives when nobody said anything (ADR-024 amendment, point 4).
    fn pads(self) -> Pads {
        match self {
            GameKind::Linux => Pads::Match,
            GameKind::Windows | GameKind::Emulator | GameKind::WindowsLauncher => Pads::Xbox,
        }
    }
}

/// Who decided (Library1 `why`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Why {
    Player,
    Package,
    Kind,
}

impl Why {
    pub fn as_str(self) -> &'static str {
        match self {
            Why::Player => "player",
            Why::Package => "package",
            Why::Kind => "kind",
        }
    }
}

/// What the next launch gives, and who decided.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Decision {
    pub pads: Pads,
    pub why: Why,
}

/// The rule: the first that says something. RUY-2314's list of tested games goes between the package
/// and the kind.
pub fn decide(player: Option<Pads>, package: Option<Pads>, kind: GameKind) -> Decision {
    let said = [(player, Why::Player), (package, Why::Package)];
    said.into_iter()
        .find_map(|(pads, why)| pads.map(|pads| Decision { pads, why }))
        .unwrap_or(Decision {
            pads: kind.pads(),
            why: Why::Kind,
        })
}

/// An installed app that has a choice.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct App {
    /// Its Flatpak id, the key its choice is stored under.
    pub id: String,
    pub kind: GameKind,
    /// The hint of its package.
    pub package: Option<Pads>,
    /// It is not one game but an emulator or a launcher: its choice counts for every game it runs.
    /// A `.play` is one game, whatever its runner.
    pub runs_games: bool,
}

/// The item `id` among the Flatpak items `items`. `NoChoice` for what the console does not ask about:
/// Steam and its games (Steam Input makes its own pad), a ROM (its emulator has the choice), the
/// console's own apps (the kit reads the console's Xbox pad) and an app that is no game.
pub fn app_of(items: &[Item], id: &str) -> Result<App, Status> {
    let (app, item) = flatpak_app(items, id, Status::NoChoice)?;
    let kind = kind_of(app, item).ok_or(Status::NoChoice)?;
    Ok(App {
        id: app.to_owned(),
        kind,
        package: item.play.as_ref().and_then(|play| play.controller_pads),
        runs_games: item.play.is_none()
            && matches!(kind, GameKind::Emulator | GameKind::WindowsLauncher),
    })
}

/// What `item` is when it has a choice (the item record's `controller_choice`, `windows` and
/// `runs_games`).
pub fn choice_app(item: &Item) -> Option<App> {
    app_of(std::slice::from_ref(item), &item.id).ok()
}

fn kind_of(app: &str, item: &Item) -> Option<GameKind> {
    if app == STEAM_APP_ID || installation_for(app) == Installation::Image {
        return None;
    }
    if WINDOWS_LAUNCHERS.contains(&app) {
        return Some(GameKind::WindowsLauncher);
    }
    if let Some(play) = &item.play {
        return Some(play_kind(play));
    }
    if item.emulator || !item.systems.is_empty() {
        return Some(GameKind::Emulator);
    }
    (item.kind == Kind::Game).then_some(GameKind::Linux)
}

/// The kind of a `.play` game, by its `run.runner`.
fn play_kind(play: &PlayInfo) -> GameKind {
    match play.runner_kind.as_deref() {
        Some("native" | "engine") => GameKind::Linux,
        Some("emulator") => GameKind::Emulator,
        _ => GameKind::Windows,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::Source;
    use crate::flatpak::{parse_list, FixtureLister};
    use ruya_play_format::limits::{CONTROLLER_PADS, RUNNERS};

    fn flatpak(app: &str, kind: Kind) -> Item {
        Item {
            id: format!("flatpak:{app}"),
            kind,
            title: app.into(),
            source: Source::Flatpak,
            launch: format!("flatpak:{app}"),
            art: Vec::new(),
            last_played: 0,
            added: 0,
            play: None,
            declared: Vec::new(),
            rom: None,
            systems: Vec::new(),
            image: false,
            emulator: false,
            remote: String::new(),
        }
    }

    fn play(runner: Option<&str>, hint: Option<Pads>) -> Item {
        let mut item = flatpak("play.org.example.hop", Kind::Game);
        item.play = Some(PlayInfo {
            runner_kind: runner.map(str::to_owned),
            controller_pads: hint,
            ..PlayInfo::default()
        });
        item
    }

    fn emulator(kind: Kind) -> Item {
        let mut item = flatpak("org.example.Emu", kind);
        item.systems = vec!["psx".into()];
        item
    }

    /// The table of the lead's review on RUY-2303, section 1: every kind, with nobody's say.
    #[test]
    fn automatic_goes_by_the_kind_of_game() {
        use Pads::{Match, Xbox};
        let game = |app: &str| flatpak(app, Kind::Game);
        let rows = [
            (game("org.example.Racer"), Some(Match)),
            (play(Some("native"), None), Some(Match)),
            (play(Some("engine"), None), Some(Match)),
            (play(Some("wine"), None), Some(Xbox)),
            (play(Some("proton"), None), Some(Xbox)),
            (play(Some("emulator"), None), Some(Xbox)),
            (play(Some("later"), None), Some(Xbox)),
            (play(None, None), Some(Xbox)),
            (emulator(Kind::Game), Some(Xbox)),
            (emulator(Kind::App), Some(Xbox)),
            (game("com.heroicgameslauncher.hgl"), Some(Xbox)),
            (game("net.lutris.Lutris"), Some(Xbox)),
            (flatpak("com.usebottles.bottles", Kind::App), Some(Xbox)),
            // No choice.
            (game("com.valvesoftware.Steam"), None),
            (game("org.ruyaos.Racer"), None),
            (flatpak("org.ruyaos.RomManager", Kind::App), None),
            (flatpak("org.example.Browser", Kind::App), None),
        ];
        for (item, pads) in rows {
            let id = item.id.clone();
            assert_eq!(choice_app(&item).is_some(), pads.is_some(), "{id}");
            let decided = app_of(&[item], &id).map(|app| decide(None, app.package, app.kind));
            let wanted = pads.map(|pads| Decision {
                pads,
                why: Why::Kind,
            });
            assert_eq!(decided, wanted.ok_or(Status::NoChoice), "{id}");
        }
    }

    /// The kind from an installed app's own files, without a readable `systems.toml`: the categories
    /// tell an emulator, also one that declares its systems.
    #[test]
    fn an_emulator_is_told_by_its_categories() {
        let id = "org.example.Emu";
        let row = format!("{id}\tEmu\tflathub\n");
        let declares = "<component><custom><value key=\"x-ruya-systems\">psx</value></custom>\
                        </component>";
        for (categories, metainfo, wanted) in [
            ("Game;Emulator;", "", Ok(GameKind::Emulator)),
            ("Game;Emulator;", declares, Ok(GameKind::Emulator)),
            ("Game;ArcadeGame;", "", Ok(GameKind::Linux)),
            ("System;Emulator;", "", Err(Status::NoChoice)),
        ] {
            let desktop = format!("[Desktop Entry]\nCategories={categories}\n");
            let lister = FixtureLister::new(&row)
                .with_desktop(id, &desktop)
                .with_metainfo(id, metainfo);
            let items = parse_list(&row, Installation::System, &lister, None);
            let kind = app_of(&items, &format!("flatpak:{id}")).map(|app| app.kind);
            assert_eq!(kind, wanted, "{categories} {metainfo}");
        }
    }

    #[test]
    fn steam_games_and_roms_have_no_choice_and_an_absent_app_is_unknown() {
        let items = [flatpak("org.example.Racer", Kind::Game)];
        let rom = format!("rom:{}", "0".repeat(32));
        for id in ["steam:220", rom.as_str()] {
            assert_eq!(app_of(&items, id), Err(Status::NoChoice), "{id}");
        }
        for id in ["flatpak:org.example.Gone", "org.example.Racer", ""] {
            assert_eq!(app_of(&items, id), Err(Status::Unknown), "{id}");
        }
    }

    /// Player, package, kind: every combination.
    #[test]
    fn the_player_goes_before_the_package_and_the_package_before_the_kind() {
        let says = [None, Some(Pads::Match), Some(Pads::Xbox)];
        let kinds = [
            GameKind::Linux,
            GameKind::Windows,
            GameKind::Emulator,
            GameKind::WindowsLauncher,
        ];
        for kind in kinds {
            for player in says {
                for package in says {
                    let wanted = match (player, package) {
                        (Some(pads), _) => (pads, Why::Player),
                        (None, Some(pads)) => (pads, Why::Package),
                        (None, None) => (kind.pads(), Why::Kind),
                    };
                    let got = decide(player, package, kind);
                    assert_eq!(
                        (got.pads, got.why),
                        wanted,
                        "{player:?} {package:?} {kind:?}"
                    );
                }
            }
        }
    }

    #[test]
    fn the_hint_of_a_package_reaches_the_rule() {
        let app = |hint| {
            let item = play(Some("proton"), hint);
            app_of(&[item], "flatpak:play.org.example.hop").unwrap()
        };
        assert_eq!(app(Some(Pads::Match)).package, Some(Pads::Match));
        assert_eq!(app(None).package, None);
    }

    /// The words are the contract's and the format's, both ways.
    #[test]
    fn the_words_are_the_contracts_and_the_formats() {
        for word in CONTROLLER_PADS {
            assert_eq!(Pads::parse(word).map(Pads::as_str), Some(word));
            assert_eq!(parse_choice(word).map(choice_word), Ok(word));
        }
        assert_eq!(parse_choice("auto"), Ok(None));
        assert_eq!(choice_word(None), "auto");
        for word in ["", "Match", "dualsense"] {
            assert_eq!(parse_choice(word), Err(Status::Invalid), "{word}");
        }
        assert_eq!(Pads::parse("auto"), None, "a package cannot say auto");
        let xml = include_str!("../../../api/dbus/org.ruyaos.Library1.xml");
        for why in [Why::Player, Why::Package, Why::Kind] {
            assert!(
                xml.contains(&format!("    \"{}\" ", why.as_str())),
                "{why:?}"
            );
        }
        // The runners the rule names are the format's.
        for runner in ["native", "engine", "emulator"] {
            assert!(RUNNERS.contains(&runner), "{runner}");
        }
    }
}
