//! What `ListItems` serves (ADR-045): the Flatpak items of the system installation and the ROM
//! collection's entries (both console-wide, RUY-144) plus the Steam items of the active profile, as
//! the games they make under that profile's links (RUY-137, `games.rs`). Each profile's Steam items
//! are kept (a put for a profile that is not active changes nothing visible); a switch of the
//! active profile shows its list. Pure.

use std::collections::{BTreeSet, HashMap};

use crate::catalog::{self, Item, Scan};
use crate::games::{self, Game, GameChoices};
use crate::pictures::{App, Icons};
use crate::romlink;
use ruya_flatpak::Installation;
use ruya_ids::ItemId;
use ruya_play_format::manifest::RomRequirement;

/// May the caller with this Unix uid make the root-only calls (`PutProfileItems`,
/// `SetActiveProfile`)? Only root, which is ruya-session (its unit has no `User=`). The bus policy
/// denies them to ruya-shell as well; this is the service's own check.
pub fn may_put(uid: u32) -> bool {
    uid == 0
}

/// The art role of an app's icon.
const ICON: &str = "icon";

/// Whether the Flatpak `item` brings no icon of its own.
fn wants_icon(item: &Item) -> bool {
    item.art.iter().all(|(role, _)| role != ICON)
}

/// The lists and the merged view, kept in step.
#[derive(Debug, Default)]
pub struct View {
    /// The signed-in profile (`SetActiveProfile`), "" for nobody.
    active: String,
    flatpak: Vec<Item>,
    /// The ROM collection's entries (`roms.rs`), every profile's.
    roms: Vec<Item>,
    /// Each profile's last Steam read, whole: its items, its games not ready and its completeness.
    steam: HashMap<String, Scan>,
    /// The active profile's links and preferences.
    choices: GameChoices,
    /// The installations of the active profile's view.
    merged: Vec<Item>,
    /// What `ListItems` serves.
    games: Vec<Game>,
    /// The Flatpak list held now came from a complete scan.
    flatpak_complete: bool,
    /// The checked icon of each Flatpak item that has one (`pictures.rs`), over all scans: a new
    /// scan's items keep theirs until the worker has looked again.
    icons: Icons,
    /// The ROM collection was read in this run (a failed read changes nothing).
    roms_read: bool,
}

impl View {
    /// No profile active, the Flatpak items of a first scan.
    pub fn new(flatpak: Vec<Item>) -> Self {
        let mut view = View {
            flatpak,
            ..View::default()
        };
        view.relink();
        view.remerge();
        view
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

    /// Every installation of the active profile's view (each game's, ungrouped).
    pub fn items(&self) -> &[Item] {
        &self.merged
    }

    /// The games `ListItems` serves.
    pub fn games(&self) -> &[Game] {
        &self.games
    }

    /// The games `profile` would see with `choices`: the active profile's view for it, else the
    /// console's items and its own Steam items (the installation calls take any profile).
    pub fn games_of(&self, profile: &str, choices: &GameChoices) -> Vec<Game> {
        games::group(&self.merged_for(profile), choices)
    }

    pub fn active(&self) -> &str {
        &self.active
    }

    /// The Flatpak items of the last scan (the Play-with candidates are among them).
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
    fn merged_for(&self, profile: &str) -> Vec<Item> {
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

    /// Merges and groups again; true when the served list changed.
    fn remerge(&mut self) -> bool {
        self.merged = self.merged_for(&self.active);
        let fresh = games::group(&self.merged, &self.choices);
        let changed = fresh != self.games;
        self.games = fresh;
        changed
    }

    /// The profile's Steam read, replacing its last one (kept for a profile that is not active:
    /// only the active profile's list is merged). An incomplete one is served as it is listed.
    /// True when the served list changed.
    pub fn put(&mut self, profile: &str, read: Scan) -> bool {
        self.steam.insert(profile.to_owned(), read);
        self.remerge()
    }

    /// The profiles something is kept of: a Steam read, or the active one's choices.
    pub fn profiles(&self) -> BTreeSet<String> {
        let mut profiles: BTreeSet<String> = self.steam.keys().cloned().collect();
        if self.choices != GameChoices::default() {
            profiles.insert(self.active.clone());
        }
        profiles
    }

    /// Drops the Steam read of the profiles `gone`, and the choices of the active one when it is
    /// among them (who is active is ruya-session's to say). True when the served list changed.
    pub fn drop_profiles(&mut self, gone: &BTreeSet<String>) -> bool {
        self.steam.retain(|profile, _| !gone.contains(profile));
        if gone.contains(&self.active) {
            self.choices = GameChoices::default();
        }
        self.remerge()
    }

    /// The signed-in profile ("" = nobody: Flatpak items only) and its links and preferences. True
    /// when the served list changed.
    pub fn set_active(&mut self, profile: &str, choices: GameChoices) -> bool {
        if profile == self.active && choices == self.choices {
            return false;
        }
        profile.clone_into(&mut self.active);
        self.choices = choices;
        self.remerge()
    }

    /// `profile`'s links and preferences after a change; only the active profile's are served.
    /// True when the served list changed.
    pub fn set_choices(&mut self, profile: &str, choices: GameChoices) -> bool {
        if profile != self.active {
            return false;
        }
        self.set_active(profile, choices)
    }

    /// The Flatpak items of a new scan; `complete` when both installations were listed (an
    /// incomplete scan is the list we have, not proof that anything is gone: `is_gone`). True when the served
    /// list changed.
    pub fn set_flatpak(&mut self, items: Vec<Item>, complete: bool) -> bool {
        self.flatpak_complete = complete;
        self.flatpak = items;
        self.relink();
        self.remerge()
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

    /// The icons found since. True when the served list changed.
    pub fn set_icons(&mut self, icons: Icons) -> bool {
        self.icons = icons;
        self.remerge()
    }

    /// The ROM items of a new, successful read of the collection. True when the served list
    /// changed, and at the first read, also of an empty collection: `rom_matches` has an answer from
    /// then on, and who asked before waits for `ItemsChanged`.
    pub fn set_roms(&mut self, items: Vec<Item>) -> bool {
        let first = !std::mem::replace(&mut self.roms_read, true);
        self.roms = items;
        self.relink();
        self.remerge() || first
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

    fn ids(view: &View) -> Vec<&str> {
        view.items().iter().map(|i| i.id.as_str()).collect()
    }

    impl View {
        /// A switch with no links.
        fn set_active_plain(&mut self, profile: &str) -> bool {
            self.set_active(profile, GameChoices::default())
        }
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
            let item = view.items().iter().find(|i| i.id == id).unwrap();
            item.art.clone()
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
    fn the_games_follow_the_active_profiles_links() {
        let mut view = View::new(flatpak());
        view.put("p1", Scan::whole(vec![steam("10")]));
        let links = linked("flatpak:org.example.App", "steam:10");
        assert!(view.set_active("p1", links.clone()), "p1's own grouping");
        assert_eq!(view.games().len(), 1);
        assert_eq!(view.games()[0].installations.len(), 2);
        assert_eq!(
            ids(&view),
            ["flatpak:org.example.App", "steam:10"],
            "items stay ungrouped"
        );
        assert!(
            !view.set_choices("p2", GameChoices::default()),
            "p2 is not in front"
        );
        assert!(
            view.set_choices("p1", GameChoices::default()),
            "an unlink splits"
        );
        assert_eq!(view.games().len(), 2);
        assert!(!view.set_choices("p1", GameChoices::default()), "no change");
        // Another profile's view, for its own calls.
        view.put("p2", Scan::whole(vec![steam("20")]));
        let theirs = view.games_of("p2", &linked("flatpak:org.example.App", "steam:20"));
        assert_eq!(theirs.len(), 1);
        assert_eq!(view.games().len(), 2, "the served list is p1's");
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
            sha1: None,
            size: 0,
            ports: Vec::new(),
        });
        item
    }

    /// RUY-144: the ROM items are the console's, in every profile's view and nobody's, and each
    /// profile groups them under its own links.
    #[test]
    fn rom_items_are_every_profiles_and_grouped_by_the_active_ones_links() {
        let mut view = View::new(flatpak());
        let set = rom(1, "Ashen Odyssey");
        assert!(view.set_roms(vec![set.clone()]));
        assert!(
            ids(&view).contains(&set.id.as_str()),
            "nobody's view has it"
        );
        view.put("p1", Scan::whole(vec![steam("10")]));
        assert!(view.set_active("p1", linked(&set.id, "steam:10")));
        assert_eq!(view.games().len(), 2, "the Flatpak app and the linked game");
        let game = view.games().iter().find(|g| g.holds(&set.id)).unwrap();
        assert_eq!(game.installations.len(), 2);
        assert!(view.set_active_plain("p2"));
        assert!(view
            .games()
            .iter()
            .any(|g| g.id == set.id && g.installations.len() == 1));
        assert!(!view.set_roms(vec![set.clone()]), "the same read again");
        assert!(view.set_roms(Vec::new()), "a collection emptied");
        assert!(!ids(&view).contains(&set.id.as_str()));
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
        view.set_active("p1", choices);
        let before = view.games().to_vec();
        // The same entry read again (a new list), and two more entries of one title.
        view.set_roms(vec![rom(2, "Same"), rom(3, "Twin"), rom(4, "Twin")]);
        let linked_game = view.games().iter().find(|g| g.holds(&first.id)).unwrap();
        assert_eq!(
            linked_game, &before[0],
            "the link and the preference survive the read"
        );
        assert_eq!(linked_game.preferred().id, "flatpak:org.example.App");
        let twins: Vec<&Game> = view
            .games()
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
    fn nobody_active_serves_the_flatpak_items_only() {
        let mut view = View::new(flatpak());
        assert_eq!(view.active(), "");
        assert!(
            !view.put("p1", Scan::whole(vec![steam("10")])),
            "p1 is not active"
        );
        assert_eq!(ids(&view), ["flatpak:org.example.App"]);
    }

    #[test]
    fn a_put_for_another_profile_is_kept_and_shows_on_the_switch() {
        let mut view = View::new(flatpak());
        assert!(!view.set_active_plain("p1"), "p1 has no Steam items yet");
        assert!(view.put("p1", Scan::whole(vec![steam("10")])));
        assert!(
            !view.put("p2", Scan::whole(vec![steam("20")])),
            "p2 is not in front"
        );
        assert_eq!(ids(&view), ["flatpak:org.example.App", "steam:10"]);
        assert!(view.set_active_plain("p2"), "the switch changes the list");
        assert_eq!(ids(&view), ["flatpak:org.example.App", "steam:20"]);
        assert!(
            view.set_active_plain(""),
            "a sign-out hides every Steam item"
        );
        assert_eq!(ids(&view), ["flatpak:org.example.App"]);
        assert!(view.set_active_plain("p1"));
        assert_eq!(ids(&view), ["flatpak:org.example.App", "steam:10"]);
    }

    #[test]
    fn only_a_change_of_the_served_list_counts() {
        let mut view = View::new(flatpak());
        view.set_active_plain("p1");
        assert!(view.put("p1", Scan::whole(vec![steam("10")])));
        assert!(
            !view.put("p1", Scan::whole(vec![steam("10")])),
            "the same list again"
        );
        assert!(!view.set_active_plain("p1"), "the same profile again");
        view.put("p2", Scan::whole(vec![steam("10")]));
        assert!(!view.set_active_plain("p2"), "p2 has the same games");
        assert!(view.set_flatpak(Vec::new(), true));
        assert_eq!(ids(&view), ["steam:10"]);
        assert!(!view.set_flatpak(Vec::new(), true));
        assert!(
            view.put("p2", Scan::whole(Vec::new())),
            "an empty put empties the list"
        );
        assert!(view.items().is_empty());
    }
}
