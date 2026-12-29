//! A stand-in for Input1's seats, for the test of a service that reads them (ruya-platform, RUY-2362):
//! the test sets what ListPlayers answers.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use zbus::{fdo, interface, OwnedVariant};

/// A record of ListPlayers.
pub type Player = HashMap<String, OwnedVariant>;

/// Serve it at Input1's path; a clone sets the answer of the served one.
#[derive(Clone, Default)]
pub struct Input1(Arc<Mutex<Option<Vec<Player>>>>);

impl Input1 {
    /// What ListPlayers answers from now on; `None`, as at first, is an error.
    pub fn answer(&self, players: Option<Vec<Player>>) {
        *self.0.lock().unwrap() = players;
    }
}

#[interface(name = "org.ruyaos.Input1")]
impl Input1 {
    fn list_players(&self) -> fdo::Result<Vec<Player>> {
        let players = self.0.lock().unwrap();
        let players = players
            .as_ref()
            .ok_or_else(|| fdo::Error::Failed("no seats".into()))?;
        let copy = |player: &Player| {
            let entry = |(k, v): (&String, &OwnedVariant)| (k.clone(), v.try_clone().unwrap());
            player.iter().map(entry).collect()
        };
        Ok(players.iter().map(copy).collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_stand_in_serves_the_contract_s_list_players() {
        let xml = crate::read_contract("org.ruyaos.Input1.xml");
        let names = xml.split("name=\"").skip(1).filter_map(|rest| {
            let member = ["<method ", "<signal ", "<property "];
            let before = &xml[..rest.as_ptr() as usize - xml.as_ptr() as usize];
            let of_member = member
                .iter()
                .any(|m| before.ends_with(&format!("{m}name=\"")));
            rest.split('"').next().filter(|_| of_member)
        });
        let not_served: Vec<&str> = names.filter(|name| *name != "ListPlayers").collect();
        crate::assert_serves("org.ruyaos.Input1.xml", &Input1::default(), &not_served);
    }
}
