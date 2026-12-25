//! Which games are open (RUY-2307), so that no Move takes one: OpenEntry marks an entry for the app instance it
//! is opened for, its holder, and SetHeld says all a holder has open. In memory alone, and part of `Shared`.
//!
//! **An open and a move.** OpenEntry marks the entry under the read lock it found it with
//! (`Shared::open_entry`). A move takes the games of a batch that nobody has open, right before it writes their
//! new place ([`Marks::leave`]), and holds them until that is written: an OpenEntry of one of them is `Busy`
//! meanwhile. The new index comes in under the write lock, so an open that found the old place either marked it
//! before the move asked, and the game stays, or it is `Busy`.
//!
//! **Nobody knows** what is open after ruya-platform ended: its own records go with it, and nothing says when
//! those apps end. So its marks go too ([`Marks::left`]). A game that runs on loses nothing when it is moved, as its
//! files stay open; a mark that nobody ends would keep a game where it is until the next start.
//! After a restart of this service ruya-platform sends every holder's again.

use std::collections::{BTreeMap, HashSet};
use std::sync::{Mutex, MutexGuard, PoisonError};

use futures_lite::StreamExt as _;
use zbus::Connection;

use crate::devices::owner_changes;
use crate::status::Status;

/// The bus name of ruya-platform.
pub const PLATFORM_NAME: &str = "org.ruyaos.Platform1";
/// The longest holder, in bytes.
pub const MAX_HOLDER: usize = 64;

/// For whom an entry is opened.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Holder {
    /// The unique bus name of the caller.
    by: String,
    /// Its token for the app instance.
    token: String,
}

impl Holder {
    /// `InvalidArgument` for a token that is empty, longer than [`MAX_HOLDER`] or not plain text.
    pub fn new(by: &str, token: &str) -> Result<Holder, Status> {
        if token.is_empty() || token.len() > MAX_HOLDER || !ruya_ids::plain_text(token) {
            return Err(Status::InvalidArgument);
        }
        Ok(Holder {
            by: by.to_owned(),
            token: token.to_owned(),
        })
    }
}

#[derive(Debug, Default)]
struct State {
    /// By token: who said it, and the entries that are open for it.
    held: BTreeMap<String, (String, HashSet<String>)>,
    /// The entries whose new place is written now.
    leaving: HashSet<String>,
    /// The unique names of the ruya-platforms that left. The bus gives none out again, so a call of one that
    /// is still worked on marks nothing.
    left: HashSet<String>,
}

/// The marks (module docs). A leaf of the lock order.
#[derive(Debug, Default)]
pub struct Marks(Mutex<State>);

/// The entries a move takes, until it is dropped.
#[must_use]
pub(crate) struct Leaving<'a>(&'a Marks);

impl Drop for Leaving<'_> {
    fn drop(&mut self) {
        self.0.state().leaving.clear();
    }
}

impl Marks {
    /// Plain sets, right after every step, so a poisoned lock is taken over as it is.
    fn state(&self) -> MutexGuard<'_, State> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Nothing is marked, and nobody is told what is, until this is dropped.
    #[cfg(test)]
    pub(crate) fn hold(&self) -> impl Drop + '_ {
        self.state()
    }

    /// The entry `id` is open for `holder` (`None`: for nobody that is known) from now on; whether it was not
    /// before. `Busy` while a move takes it. Call it under the collection's read lock that found the entry.
    pub(crate) fn open(&self, holder: Option<&Holder>, id: &str) -> Result<bool, Status> {
        let mut state = self.state();
        if state.leaving.contains(id) {
            return Err(Status::Busy);
        }
        let Some(holder) = holder.filter(|holder| !state.left.contains(&holder.by)) else {
            return Ok(false);
        };
        let (by, ids) = state.held.entry(holder.token.clone()).or_default();
        by.clone_from(&holder.by);
        Ok(ids.insert(id.to_owned()))
    }

    /// The open of `id` for `holder`, which was the first, came to nothing.
    pub(crate) fn not_opened(&self, holder: &Holder, id: &str) {
        let mut state = self.state();
        if let Some((_, ids)) = state.held.get_mut(&holder.token) {
            ids.remove(id);
            if ids.is_empty() {
                state.held.remove(&holder.token);
            }
        }
    }

    /// SetHeld: `ids` is all that `holder` has open.
    pub(crate) fn set(&self, holder: Holder, ids: HashSet<String>) {
        let mut state = self.state();
        match ids.is_empty() || state.left.contains(&holder.by) {
            true => state.held.remove(&holder.token),
            false => state.held.insert(holder.token, (holder.by, ids)),
        };
    }

    /// The caller with the unique bus name `by` left the bus: what it marked is not known any more.
    pub fn left(&self, by: &str) {
        let mut state = self.state();
        state.held.retain(|_, (of, _)| of != by);
        state.left.insert(by.to_owned());
    }

    /// Whether one of `ids` is open.
    pub(crate) fn is_any_open<'a>(&self, mut ids: impl Iterator<Item = &'a String>) -> bool {
        let state = self.state();
        ids.any(|id| state.is_open(id))
    }

    /// The entries of `ids` that nobody has open, which a move takes: no OpenEntry gets one until the guard is
    /// dropped. For one batch at a time, as one move runs at a time.
    pub(crate) fn leave(&self, ids: &[String]) -> (HashSet<String>, Leaving<'_>) {
        let mut state = self.state();
        let closed = ids.iter().filter(|id| !state.is_open(id));
        let closed: HashSet<String> = closed.cloned().collect();
        state.leaving.clone_from(&closed);
        drop(state);
        (closed, Leaving(self))
    }
}

impl State {
    fn is_open(&self, id: &str) -> bool {
        self.held.values().any(|(_, ids)| ids.contains(id))
    }
}

/// The unique name of each owner of `name` that leaves the bus or gives the name up. `None` (logged) when the bus
/// refuses to say: its marks then stay until the next start.
pub async fn follow_owner(
    connection: &Connection,
    name: &'static str,
) -> Option<impl futures_lite::Stream<Item = String> + Unpin> {
    let changes = owner_changes(connection, name).await;
    let refused = |e| eprintln!("ruya-gamedata: cannot follow the restarts of {name}: {e}");
    let changes = changes.map_err(refused).ok()?;
    Some(changes.filter_map(|message| {
        let body = message.ok()?;
        let (_, old, _): (String, String, String) = body.body().deserialize().ok()?;
        (!old.is_empty()).then_some(old)
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn holder(by: &str, token: &str) -> Holder {
        Holder::new(by, token).unwrap()
    }

    fn ids(list: &[&str]) -> HashSet<String> {
        list.iter().map(|id| (*id).to_owned()).collect()
    }

    fn open(marks: &Marks) -> Vec<&'static str> {
        let all = ["a", "b", "c"].into_iter();
        all.filter(|id| marks.is_any_open([(*id).to_owned()].iter()))
            .collect()
    }

    #[test]
    fn a_holder_is_a_short_plain_token() {
        for bad in ["", "a\nb", &"x".repeat(MAX_HOLDER + 1)] {
            assert_eq!(Holder::new(":1.1", bad), Err(Status::InvalidArgument));
        }
        assert!(Holder::new(":1.1", &"x".repeat(MAX_HOLDER)).is_ok());
    }

    /// An entry two instances have open is open until both ended; SetHeld replaces what its holder had, and an open
    /// that came to nothing leaves what was open before.
    #[test]
    fn a_game_is_open_until_its_last_holder_ends() {
        let marks = Marks::default();
        let (one, two) = (holder(":1.1", "one"), holder(":1.1", "two"));
        assert_eq!(marks.open(Some(&one), "a"), Ok(true));
        assert_eq!(marks.open(Some(&one), "a"), Ok(false), "a second time");
        assert_eq!(marks.open(Some(&two), "a"), Ok(true));
        assert_eq!(marks.open(None, "c"), Ok(false));
        assert_eq!(open(&marks), ["a"]);
        marks.set(one.clone(), ids(&["b"]));
        assert_eq!(open(&marks), ["a", "b"]);
        marks.not_opened(&two, "a");
        assert_eq!(open(&marks), ["b"]);
        marks.set(one, ids(&[]));
        assert_eq!(open(&marks), [""; 0]);
        assert!(marks.state().held.is_empty(), "nothing is kept of it");
    }

    /// The marks of a ruya-platform go with it, and not those the next one has made by the time that is heard,
    /// also for a holder both know.
    #[test]
    fn the_marks_go_with_the_one_that_made_them() {
        let marks = Marks::default();
        marks.open(Some(&holder(":1.1", "one")), "a").unwrap();
        marks.open(Some(&holder(":1.1", "two")), "b").unwrap();
        marks.open(Some(&holder(":1.2", "two")), "c").unwrap();
        marks.left(":1.1");
        assert_eq!(open(&marks), ["b", "c"]);
        marks.left(":1.2");
        assert_eq!(open(&marks), [""; 0]);
        // Its calls that were still worked on.
        assert_eq!(marks.open(Some(&holder(":1.2", "two")), "a"), Ok(false));
        marks.set(holder(":1.2", "two"), ids(&["b"]));
        assert_eq!(open(&marks), [""; 0], "nobody could end these");
    }

    /// A move takes what nobody has open, and until it wrote the index nobody opens that.
    #[test]
    fn what_a_move_takes_is_not_opened_meanwhile() {
        let marks = Marks::default();
        let one = holder(":1.1", "one");
        marks.open(Some(&one), "a").unwrap();
        let (taken, leaving) = marks.leave(&["a".to_owned(), "b".to_owned()]);
        assert_eq!(taken, ids(&["b"]));
        for who in [Some(&one), None] {
            assert_eq!(marks.open(who, "b"), Err(Status::Busy));
        }
        assert_eq!(marks.open(Some(&one), "a"), Ok(false));
        drop(leaving);
        assert_eq!(marks.open(Some(&one), "b"), Ok(true));
    }
}
