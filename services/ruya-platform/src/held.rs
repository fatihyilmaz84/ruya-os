//! What GameData1 is told of the games that are open (RUY-2307), so that it moves none of them: each instance that
//! opens a game has a token, its *holder*. OpenEntry names it, and GameData1 marks the entry before it opens it;
//! `SetHeld(holder, ids)` replaces what is marked for it.
//!
//! SetHeld is sent when an OpenRom came to nothing after GameData1 was asked, by that OpenRom ([`tell`]), as the
//! instance has no other one in flight; and by [`run`] when an instance or its profile ended, and for every holder
//! when GameData1 has a new owner on the bus, which knows nothing. One that does not arrive is sent again every
//! [`AGAIN`]. The ids are read when it is sent, and it is sent again when they are others once it was answered: an
//! OpenRom that ran beside it may have been marked before it.
//!
//! After a restart of this service nobody knows which games are open, here (`Manage.HeldOpen`) or there: GameData1
//! forgets the marks of a ruya-platform that left the bus.

use std::collections::{BTreeMap, BTreeSet};
use std::sync::Mutex;
use std::time::Duration;

use async_channel::{Receiver, Sender};

use crate::door::{with, Platform};
use crate::gamedata::GameData;
use crate::roms::{self, Instance, RequestIds};
use crate::Status;

/// How long after a SetHeld that did not arrive it is sent again.
const AGAIN: Duration = Duration::from_secs(5);

/// The holder of an instance, from its first open on.
#[derive(Debug)]
struct Holder {
    token: String,
    /// The entry an OpenRom of it asks GameData1 for now.
    opening: Option<String>,
}

/// The holders, and those GameData1 has to be told about (module docs).
#[derive(Debug)]
pub(crate) struct Holders {
    of: BTreeMap<Instance, Holder>,
    /// The tokens a SetHeld is due for, also of instances that ended.
    due: BTreeSet<String>,
    tokens: RequestIds,
    wake: (Sender<()>, Receiver<()>),
}

impl Default for Holders {
    fn default() -> Self {
        Holders {
            of: BTreeMap::new(),
            due: BTreeSet::new(),
            tokens: RequestIds::default(),
            wake: async_channel::bounded(1),
        }
    }
}

impl Holders {
    /// `instance` asks GameData1 for `rom` now: its token.
    pub(crate) fn begin(&mut self, instance: &Instance, rom: &str) -> String {
        let tokens = &mut self.tokens;
        let holder = self.of.entry(instance.clone()).or_insert_with(|| Holder {
            token: tokens.next(),
            opening: None,
        });
        holder.opening = Some(rom.to_owned());
        holder.token.clone()
    }

    /// The OpenRom [`Holders::begin`] began is over; a holder that `has` nothing open is none any more.
    pub(crate) fn end(&mut self, instance: &Instance, token: &str, has: bool) {
        if let Some(holder) = self.of.get_mut(instance).filter(|h| h.token == token) {
            holder.opening = None;
            if !has {
                self.of.remove(instance);
            }
        }
    }

    /// The instances `gone` ended.
    pub(crate) fn end_where(&mut self, gone: impl Fn(&Instance) -> bool) {
        for (_, holder) in self.of.extract_if(.., |i, _| gone(i)) {
            self.due.insert(holder.token);
        }
        self.wake();
    }

    /// GameData1 has a new owner on the bus: it is told of every holder. One that ended stays due: the new owner may
    /// have served its last open before this was heard.
    fn all_due(&mut self) {
        self.due.extend(self.of.values().map(|h| h.token.clone()));
        self.wake();
    }

    #[cfg(test)]
    pub(crate) fn is_empty(&self) -> bool {
        self.of.is_empty()
    }

    #[cfg(test)]
    pub(crate) fn due(&self) -> Vec<String> {
        self.due.iter().cloned().collect()
    }

    fn wake(&self) {
        if !self.due.is_empty() {
            // Full: a wake waits already.
            let _ = self.wake.0.try_send(());
        }
    }

    /// The instance of `token`, and what it is opening; `None` when it ended.
    fn of_token(&self, token: &str) -> Option<(&Instance, Option<&String>)> {
        let found = self.of.iter().find(|(_, h)| h.token == token);
        found.map(|(instance, h)| (instance, h.opening.as_ref()))
    }
}

/// Everything the holder `token` has open now or is opening.
fn ids(door: &mut Platform, token: &str) -> Result<BTreeSet<String>, Status> {
    let roms = roms::handler(door)?;
    let Some((instance, opening)) = roms.holders.of_token(token) else {
        return Ok(BTreeSet::new());
    };
    let open = roms.held_open.get(instance).map(|(_, ids)| ids);
    Ok(open.into_iter().flatten().chain(opening).cloned().collect())
}

/// Tell GameData1 what the holder `token` has open; false, and it is due again, when that does not arrive.
async fn told<G: GameData>(core: &Mutex<Platform>, gd: &G, token: &str) -> bool {
    let now = || with(core, |door| ids(door, token)).and_then(Result::ok);
    let mut open = now();
    while let Some(sent) = open {
        let list: Vec<String> = sent.iter().cloned().collect();
        if gd.set_held(token, &list).await.is_err() {
            with(core, |door| {
                if let Ok(roms) = roms::handler(door) {
                    roms.holders.due.insert(token.to_owned());
                }
            });
            return false;
        }
        open = now().filter(|open| *open != sent);
    }
    true
}

/// [`told`] for an OpenRom that came to nothing; [`run`] goes on with it when it does not arrive.
pub(crate) async fn tell<G: GameData>(core: &Mutex<Platform>, gd: &G, token: &str) {
    if !told(core, gd, token).await {
        with(core, |door| {
            roms::handler(door).map(|roms| roms.holders.wake())
        });
    }
}

/// Tell GameData1 of every holder that is due; whether all of it arrived.
pub(crate) async fn tell_due<G: GameData>(core: &Mutex<Platform>, gd: &G) -> bool {
    let mut all = true;
    for token in with(core, take_due).unwrap_or_default() {
        all &= told(core, gd, &token).await;
    }
    all
}

/// GameData1's name has a new owner: every holder is due.
pub(crate) fn gamedata_restarted(door: &mut Platform) {
    if let Ok(roms) = roms::handler(door) {
        roms.holders.all_due();
    }
}

/// The holders that are due now, none of them after it.
fn take_due(door: &mut Platform) -> BTreeSet<String> {
    let roms = roms::handler(door);
    roms.map_or_else(|_| BTreeSet::new(), |r| std::mem::take(&mut r.holders.due))
}

/// Tell GameData1 of every holder that is due, for as long as the door runs. After one that did not arrive
/// it waits [`AGAIN`], or for the next that is due.
pub async fn run<G: GameData>(core: &Mutex<Platform>, gd: &G) {
    let wake = with(core, |door| {
        roms::handler(door).map(|roms| roms.holders.wake.1.clone())
    });
    let Some(Ok(wake)) = wake else { return };
    let woken = || async {
        let _ = wake.recv().await;
    };
    loop {
        woken().await;
        while !tell_due(core, gd).await {
            let later = async {
                async_io::Timer::after(AGAIN).await;
            };
            futures_lite::future::or(woken(), later).await;
        }
    }
}
