//! What `ListItems` serves (ADR-045, ADR-065): the Flatpak items of the system installation and the ROM
//! collection's entries (both console-wide, RUY-144) plus the Steam items of the profile it is asked
//! for, as the games they make under that profile's links (RUY-137, `games.rs`). It keeps the lists, and
//! no idea of who is signed in. Every setter tells whether some profile's list changed or its `reading`
//! ended: then `ItemsChanged` is due. Pure.

use std::collections::{BTreeSet, HashMap};
use std::time::Instant;

use crate::catalog::{self, Item, Scan};
use crate::first_reads::{Asked, FirstReads};
use crate::games::{self, Game, GameChoices};
use crate::pictures::{App, Icons};
use crate::romlink;
use ruya_flatpak::Installation;
use ruya_ids::ItemId;
use ruya_play_format::manifest::RomRequirement;

/// May the caller with this Unix uid make the root-only call, `PutProfileItems`? Only root, which is
/// ruya-session (its unit has no `User=`). The bus policy denies it to ruya-shell as well; this is the
/// service's own check.
pub fn may_put(uid: u32) -> bool {
    uid == 0
}

/// The art role of an app's icon.
const ICON: &str = "icon";

/// Whether the Flatpak `item` brings no icon of its own.
fn wants_icon(item: &Item) -> bool {
    item.art.iter().all(|(role, _)| role != ICON)
}

/// The lists, and which first reads have ended.
#[derive(Debug, Default)]
pub struct View {
    flatpak: Vec<Item>,
    /// The ROM collection's entries (`roms.rs`), every profile's.
    roms: Vec<Item>,
    /// Each profile's last Steam read, whole: its items, its games not ready and its completeness.
    steam: HashMap<String, Scan>,
    /// The Flatpak list held now came from a complete scan.
    flatpak_complete: bool,
    /// The checked icon of each Flatpak item that has one (`pictures.rs`), over all scans: a new
    /// scan's items keep theirs until the worker has looked again.
    icons: Icons,
    /// The ROM collection was read in this run (a failed read changes nothing).
    roms_read: bool,
    first_reads: FirstReads,
}

impl View {
    /// The Flatpak items of a first scan, and nothing else read yet.
    pub fn new(flatpak: Vec<Item>) -> Self {
        View {
            flatpak,
            ..View::default()
        }
    }

    /// Whether the installation `id` is known to be gone for `profile`: the latest read of its
    /// source was complete and does not list it. False in every case of doubt: the source was not
    /// read in this run, the list held now came from an incomplete read, the item is there but not
    /// ready (a Steam game being updated), or `id` is no item id. A list that is empty because
    /// nothing is known is not one where nothing is installed, so whatever prunes by what is
    /// installed (RUY-1879) asks this and nothing else.
    pub fn is_gone(&self, profile: &str, id: &str) -> bool {
        let absent = |items: &[Item]| !items.iter().any(|i| i.id == id);
        match ruya_ids::parse_item(id) {
            Some(ItemId::Flatpak(_)) => self.flatpak_complete && absent(&self.flatpak),
            Some(ItemId::Rom(_)) => self.roms_read && absent(&self.roms),
            Some(ItemId::Steam(_)) => self.steam.get(profile).is_some_and(|read| {
                read.complete && absent(&read.items) && !read.not_ready.iter().any(|n| n == id)
            }),
            None => false,
        }
    }

    /// The games `profile` sees with its links and preferences `choices`: the console's items and its own
    /// Steam items, "" the console's alone.
    pub fn games_of(&self, profile: &str, choices: &GameChoices) -> Vec<Game> {
        games::group(&self.installations_of(profile), choices)
    }

    /// Whether a `ListItems` for `profile` is `ok` or `reading` now (`first_reads.rs`).
    pub fn ask(&mut self, profile: &str, now: Instant) -> Asked {
        self.first_reads.ask(profile, now)
    }

    /// Ends every `reading` that is at its limit; true when there was one.
    pub fn end_late_reads(&mut self, now: Instant) -> bool {
        self.first_reads.end_late(now)
    }

    /// The Flatpak items of the last scan (the Play-with candidates and the `.play` apps are among them).
    pub fn flatpak(&self) -> &[Item] {
        &self.flatpak
    }

    /// The ROM item `id` (`rom:<entry-id>`) of the collection's last read.
    pub fn rom(&self, id: &str) -> Option<&Item> {
        self.roms.iter().find(|i| i.id == id)
    }

    /// The entries of the collection that `need` can use, in the launcher's pick order
    /// (`romlink::matches`); `None` until the collection was read once in this run.
    pub fn rom_matches(&self, need: &RomRequirement) -> Option<Vec<String>> {
        self.roms_read.then(|| romlink::matches(need, &self.roms))
    }

    /// The installations `profile` sees: its Steam items, the Flatpak items and the ROM items.
    fn installations_of(&self, profile: &str) -> Vec<Item> {
        let steam = self
            .steam
            .get(profile)
            .map_or_else(Vec::new, |read| read.items.clone());
        let flatpak = self.flatpak.iter().cloned().map(|mut item| {
            if let Some(path) = self.icons.get(&item.id).filter(|_| wants_icon(&item)) {
                item.art.push((ICON.to_owned(), path.clone()));
            }
            item
        });
        let console = flatpak.chain(self.roms.iter().cloned()).collect();
        catalog::merge(steam, console)
    }

    /// Links the ports that need a ROM with the collection's entries again (`romlink.rs`): after
    /// a new scan or a new read of the collection, the only changes that can change the link.
    /// Before the first read no port says that it has no copy.
    fn relink(&mut self) {
        if self.roms_read {
            romlink::link(&mut self.flatpak, &mut self.roms);
        }
    }

    /// The profile's Steam read, replacing its last one. An incomplete one is served as it is listed.
    pub fn put(&mut self, profile: &str, read: Scan) -> bool {
        let known = self.steam.get(profile).map_or(&[][..], |r| &r.items);
        let changed = known != read.items;
        self.steam.insert(profile.to_owned(), read);
        self.steam_ended(profile) || changed
    }

    /// A Steam read of `profile` ended with nothing to put (the reader failed, its document was
    /// refused): the list stays as it was.
    pub fn steam_ended(&mut self, profile: &str) -> bool {
        self.first_reads.steam_ended(profile)
    }

    /// The profiles something is kept of here.
    pub fn profiles(&self) -> BTreeSet<String> {
        let known = self.first_reads.profiles().chain(self.steam.keys());
        known.cloned().collect()
    }

    /// Drops what is kept of the profiles `gone`.
    pub fn drop_profiles(&mut self, gone: &BTreeSet<String>) -> bool {
        let mut changed = false;
        for profile in gone {
            let had = self.steam.remove(profile);
            changed |= had.is_some_and(|read| !read.items.is_empty());
            changed |= self.first_reads.forget(profile);
        }
        changed
    }

    /// Puts new lists in with `change` and links them; true when one differs from before.
    fn replace(&mut self, change: impl FnOnce(&mut Self)) -> bool {
        let before = (self.flatpak.clone(), self.roms.clone());
        change(self);
        self.relink();
        before.0 != self.flatpak || before.1 != self.roms
    }

    /// The Flatpak items of a new scan; `complete` when both installations were listed (an
    /// incomplete scan is the list we have, not proof that anything is gone: `is_gone`).
    pub fn set_flatpak(&mut self, items: Vec<Item>, complete: bool) -> bool {
        self.flatpak_complete = complete;
        self.replace(|view| view.flatpak = items)
    }

    /// The Flatpaks whose icon is to be found (all but the `.play` apps, whose package brings it),
    /// and whether the list held now came from a complete scan.
    pub fn icons_wanted(&self) -> (Vec<App>, bool) {
        let apps = self.flatpak.iter().filter(|item| wants_icon(item));
        let apps = apps.filter_map(|item| match ruya_ids::parse_item(&item.id) {
            Some(ItemId::Flatpak(id)) => Some(App {
                item: item.id.clone(),
                id: id.to_owned(),
                remote: item.remote.clone(),
                installation: if item.image {
                    Installation::Image
                } else {
                    Installation::System
                },
            }),
            _ => None,
        });
        (apps.collect(), self.flatpak_complete)
    }

    /// The icons found since.
    pub fn set_icons(&mut self, icons: Icons) -> bool {
        let changed = icons != self.icons;
        self.icons = icons;
        changed
    }

    /// The ROM items of a new, successful read of the collection. True also at the first one of an
    /// empty collection: `rom_matches` has an answer from then on, and who asked before waits for
    /// `ItemsChanged`.
    pub fn set_roms(&mut self, items: Vec<Item>) -> bool {
        let first = !std::mem::replace(&mut self.roms_read, true);
        let changed = self.replace(|view| view.roms = items);
        self.roms_ended() || first || changed
    }

    /// A read of the collection ended, `set_roms` aside: it failed, and the list stays as it was.
    pub fn roms_ended(&mut self) -> bool {
        self.first_reads.roms_ended()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::profile_items::item;
    use crate::profile_items::Game as SteamGame;

    fn steam(appid: &str) -> Item {
        item(&SteamGame {
            appid: appid.into(),
            name: format!("Game {appid}"),
            last_played: 0,
        })
    }

    fn flatpak() -> Vec<Item> {
        let mut app = steam("1");
        app.id = "flatpak:org.example.App".into();
        app.source = catalog::Source::Flatpak;
        vec![app]
    }

    fn plain(view: &View, profile: &str) -> Vec<Game> {
        view.games_of(profile, &GameChoices::default())
    }

    fn ids(view: &View, profile: &str) -> Vec<String> {
        let games = plain(view, profile);
        games.into_iter().map(|g| g.id).collect()
    }

    #[test]
    fn a_found_icon_is_the_items_and_stays_over_a_new_scan() {
        let id = "flatpak:org.example.App";
        let mut play = flatpak().remove(0);
        play.id = "flatpak:play.org.example.game".into();
        play.art = vec![("icon".into(), "/own.webp".into())];
        let mut apps = flatpak();
        apps[0].remote = "flathub".into();
        apps.push(play);
        let mut view = View::new(apps.clone());
        let icons = Icons::from([(id.to_owned(), "/i.webp".to_owned())]);
        assert!(view.set_icons(icons.clone()));
        assert!(!view.set_icons(icons), "no change");
        let icon = |view: &View, id: &str| {
            let games = plain(view, "");
            let game = games.iter().find(|g| g.id == id).unwrap();
            game.preferred().art.clone()
        };
        assert_eq!(icon(&view, id), [("icon".into(), "/i.webp".into())]);
        assert!(!view.set_flatpak(apps, true), "a new scan of the same apps");
        let (wanted, complete) = view.icons_wanted();
        assert!(complete);
        assert_eq!(wanted.len(), 1, "the .play app has its own: {wanted:?}");
        assert_eq!(wanted[0].id, "org.example.App");
        assert_eq!(wanted[0].remote, "flathub");
        assert_eq!(wanted[0].installation, Installation::System);
        let mut image = flatpak();
        image[0].image = true;
        view.set_flatpak(image, false);
        let (wanted, complete) = view.icons_wanted();
        assert_eq!(wanted[0].installation, Installation::Image);
        assert!(!complete);
        assert!(view.set_icons(Icons::new()));
        assert_eq!(icon(&view, id), []);
        // One that got its own since the worker looked keeps that alone.
        let mut own = flatpak();
        own[0].art = vec![("icon".into(), "/own.webp".into())];
        view.set_icons(Icons::from([(id.to_owned(), "/i.webp".to_owned())]));
        view.set_flatpak(own, true);
        assert_eq!(icon(&view, id), [("icon".into(), "/own.webp".into())]);
    }

    fn linked(a: &str, b: &str) -> GameChoices {
        let mut c = GameChoices::default();
        c.links.insert(a.into(), vec![b.into()]);
        c
    }

    #[test]
    fn the_games_follow_the_links_of_the_profile_that_asks() {
        let mut view = View::new(flatpak());
        view.put("p1", Scan::whole(vec![steam("10")]));
        view.put("p2", Scan::whole(vec![steam("20")]));
        let mine = view.games_of("p1", &linked("flatpak:org.example.App", "steam:10"));
        assert_eq!(mine.len(), 1);
        assert_eq!(mine[0].installations.len(), 2);
        assert_eq!(plain(&view, "p1").len(), 2, "without the link");
        let theirs = view.games_of("p2", &linked("flatpak:org.example.App", "steam:20"));
        assert_eq!(theirs.len(), 1);
        assert!(theirs[0].holds("steam:20") && !theirs[0].holds("steam:10"));
    }

    fn rom(n: u8, title: &str) -> Item {
        let mut item = steam("0");
        item.id = ruya_ids::rom_item(&ruya_ids::entry_id_from([n; ruya_ids::ENTRY_ID_BYTES]));
        item.title = title.into();
        item.source = catalog::Source::Rom;
        item.launch = String::new();
        item.rom = Some(crate::roms::RomInfo {
            system: "psx".into(),
            system_name: "PlayStation".into(),
            region: None,
            members: 2,
            discs: 1,
            available: true,
            location: Some(ruya_ids::INTERNAL_LOCATION.into()),
            sha1: None,
            size: 0,
            ports: Vec::new(),
        });
        item
    }

    /// RUY-144: the ROM items are the console's, in every profile's view and nobody's, and each
    /// profile groups them under its own links.
    #[test]
    fn rom_items_are_every_profiles_and_grouped_by_its_own_links() {
        let mut view = View::new(flatpak());
        let set = rom(1, "Ashen Odyssey");
        assert!(view.set_roms(vec![set.clone()]));
        assert!(ids(&view, "").contains(&set.id), "nobody's view has it");
        view.put("p1", Scan::whole(vec![steam("10")]));
        let games = view.games_of("p1", &linked(&set.id, "steam:10"));
        assert_eq!(games.len(), 2, "the Flatpak app and the linked game");
        let game = games.iter().find(|g| g.holds(&set.id)).unwrap();
        assert_eq!(game.installations.len(), 2);
        assert!(plain(&view, "p2")
            .iter()
            .any(|g| g.id == set.id && g.installations.len() == 1));
        assert!(!view.set_roms(vec![set.clone()]), "the same read again");
        assert!(view.set_roms(Vec::new()), "a collection emptied");
        assert!(!ids(&view, "p1").contains(&set.id));
    }

    /// RUY-144: a new read of the collection keeps a profile's preference and link, because an
    /// entry keeps its id (GameData1's opaque entry id); and two entries with one title stay two
    /// games, each suggesting the other.
    #[test]
    fn a_rescan_keeps_preferences_and_a_title_never_merges() {
        let mut view = View::new(flatpak());
        let first = rom(2, "Same");
        let mut choices = linked(&first.id, "flatpak:org.example.App");
        choices
            .preferred
            .insert(first.id.clone(), "flatpak:org.example.App".into());
        view.set_roms(vec![first.clone()]);
        let before = view.games_of("p1", &choices);
        // The same entry read again (a new list), and two more entries of one title.
        view.set_roms(vec![rom(2, "Same"), rom(3, "Twin"), rom(4, "Twin")]);
        let games = view.games_of("p1", &choices);
        let linked_game = games.iter().find(|g| g.holds(&first.id)).unwrap();
        assert_eq!(
            linked_game, &before[0],
            "the link and the preference survive the read"
        );
        assert_eq!(linked_game.preferred().id, "flatpak:org.example.App");
        let twins: Vec<&Game> = games
            .iter()
            .filter(|g| g.preferred().title == "Twin")
            .collect();
        assert_eq!(twins.len(), 2, "one title is two games");
        assert!(twins
            .iter()
            .all(|g| g.installations.len() == 1 && g.suggestions.len() == 1));
    }

    /// RUY-1880: an id is gone only when the latest read of its source was complete and lacks it.
    #[test]
    fn only_the_latest_complete_read_says_an_id_is_gone() {
        const APP: &str = "flatpak:org.example.App";
        let set = rom(1, "Ashen Odyssey");
        let mut view = View::new(Vec::new());
        for id in [APP, set.id.as_str(), "steam:10"] {
            assert!(!view.is_gone("p1", id), "not read yet: {id}");
        }
        view.set_flatpak(Vec::new(), false);
        assert!(!view.is_gone("p1", APP), "an incomplete scan");
        view.set_flatpak(flatpak(), true);
        assert!(!view.is_gone("p1", APP), "listed");
        view.set_flatpak(Vec::new(), true);
        assert!(view.is_gone("p1", APP));
        view.set_flatpak(Vec::new(), false);
        assert!(!view.is_gone("p1", APP), "complete, then incomplete");

        view.set_roms(vec![set.clone()]);
        assert!(!view.is_gone("p1", &set.id));
        view.set_roms(Vec::new());
        assert!(view.is_gone("p1", &set.id));

        view.put("p1", Scan::whole(vec![steam("10")]));
        assert!(!view.is_gone("p1", "steam:10"), "listed");
        assert!(view.is_gone("p1", "steam:11"), "complete without it");
        assert!(!view.is_gone("p2", "steam:11"), "p2 was never read");
        let updating = Scan {
            not_ready: vec!["steam:10".into()],
            ..Scan::whole(Vec::new())
        };
        view.put("p1", updating);
        assert!(!view.is_gone("p1", "steam:10"), "not ready");
        assert!(view.is_gone("p1", "steam:11"));
        let unplugged = Scan {
            complete: false,
            ..Scan::whole(Vec::new())
        };
        view.put("p1", unplugged);
        assert!(!view.is_gone("p1", "steam:10"), "complete, then incomplete");
        assert!(!view.is_gone("p1", "nonsense"));
    }

    #[test]
    fn only_root_may_put() {
        assert!(may_put(0));
        for uid in [1, 999, 1000, 65534, u32::MAX] {
            assert!(!may_put(uid), "{uid}");
        }
    }

    #[test]
    fn a_profile_sees_the_consoles_items_and_its_own_steam_items() {
        let mut view = View::new(flatpak());
        view.put("p1", Scan::whole(vec![steam("10")]));
        view.put("p2", Scan::whole(vec![steam("20")]));
        assert_eq!(ids(&view, "p1"), ["flatpak:org.example.App", "steam:10"]);
        assert_eq!(ids(&view, "p2"), ["flatpak:org.example.App", "steam:20"]);
        for other in ["", "p3"] {
            assert_eq!(ids(&view, other), ["flatpak:org.example.App"], "{other:?}");
        }
    }

    #[test]
    fn a_setter_tells_of_a_changed_list_only() {
        let mut view = View::new(flatpak());
        view.set_roms(Vec::new());
        for profile in ["p1", "p2"] {
            view.put(profile, Scan::whole(vec![steam("10")]));
            let again = Scan {
                complete: false,
                ..Scan::whole(vec![steam("10")])
            };
            assert!(!view.put(profile, again), "the same items again");
        }
        assert!(view.set_flatpak(Vec::new(), true));
        assert!(!view.set_flatpak(Vec::new(), false));
        assert!(view.put("p2", Scan::whole(Vec::new())), "emptied");
        assert!(plain(&view, "p2").is_empty());
        assert_eq!(ids(&view, "p1"), ["steam:10"]);
    }

    /// ADR-065: the end of a profile's `reading` is told even when no item differs.
    #[test]
    fn the_end_of_the_first_reads_is_told() {
        let now = Instant::now();
        let reading = |view: &mut View, profile| view.ask(profile, now) != Asked::Ended;
        let mut view = View::new(flatpak());
        assert!(reading(&mut view, "p1") && reading(&mut view, ""));
        assert!(!view.put("p1", Scan::whole(Vec::new())), "no game, no end");
        assert!(reading(&mut view, "p1"), "the collection is not read");
        assert!(view.roms_ended(), "it could not be read");
        assert!(!reading(&mut view, "p1") && !reading(&mut view, ""));
        assert!(reading(&mut view, "p2") && reading(&mut view, "p3"));
        assert!(view.put("p2", Scan::whole(Vec::new())), "an empty library");
        assert!(view.steam_ended("p3"), "a failed reader");
        assert!(!reading(&mut view, "p2") && !reading(&mut view, "p3"));
        assert!(!view.steam_ended("p2") && !view.roms_ended(), "later ones");
        assert!(view.set_roms(Vec::new()), "`MatchRom` can answer now");
        assert!(!view.set_roms(Vec::new()));
    }

    #[test]
    fn a_profile_that_is_gone_leaves_nothing_and_its_games_are_told() {
        let mut view = View::new(flatpak());
        view.put("p1", Scan::whole(vec![steam("10")]));
        view.ask("p2", Instant::now());
        view.steam_ended("p3");
        let gone = |profile: &str| BTreeSet::from([profile.to_owned()]);
        assert_eq!(view.profiles().len(), 3);
        assert!(view.drop_profiles(&gone("p1")), "its games");
        assert!(view.drop_profiles(&gone("p2")), "it was told `reading`");
        assert!(!view.drop_profiles(&gone("p3")));
        assert!(view.profiles().is_empty());
        assert_eq!(ids(&view, "p1"), ["flatpak:org.example.App"]);
    }
}
