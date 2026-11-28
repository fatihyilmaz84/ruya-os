//! The capability keys (ADR-048 A3 and A10 point 7): one table of families, the only parser of a
//! key, and what each family is while the player has not chosen (unset). A key that is no
//! family's is not a capability at all (`invalid-argument` at Manage, refused in a permission
//! file). A family's default is a decision (ADR-022's tier-B list, ADR-046 point 4, ADR-048): only
//! "lifecycle" is allowed while unset; the ROM families ask, so an app must ask the player and
//! an unset key never turns into a silent no.

use ruya_ids::{valid_sha1, valid_system_id};

/// What a key is while the player has not chosen.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Unset {
    Allow,
    /// The app has to ask (the permission card); until then it has nothing.
    Ask,
}

impl Unset {
    /// The string ListCapabilities carries.
    pub fn as_str(self) -> &'static str {
        match self {
            Unset::Allow => "allow",
            Unset::Ask => "ask",
        }
    }
}

/// The state of one key for a (profile, app): the player's choice, else its family's default.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    Allow,
    Deny,
    Ask,
}

impl State {
    /// The stored choice (`Some(true)` allowed, `Some(false)` denied), else `unset`.
    pub fn of(choice: Option<bool>, unset: Unset) -> State {
        match (choice, unset) {
            (Some(true), _) | (None, Unset::Allow) => State::Allow,
            (Some(false), _) => State::Deny,
            (None, Unset::Ask) => State::Ask,
        }
    }
}

/// How a family's keys are written.
#[derive(Debug, Clone, Copy)]
enum Form {
    /// Exactly the family's key.
    Exact,
    /// `prefix` then a parameter that `valid` accepts.
    Param {
        prefix: &'static str,
        valid: fn(&str) -> bool,
    },
}

/// One family of keys.
#[derive(Debug, Clone, Copy)]
pub struct Family {
    /// The family as ListCapabilities names it: the key itself, or its form with a placeholder
    /// (`rom.<sha1>`).
    pub key: &'static str,
    form: Form,
    pub unset: Unset,
    /// Only an admin changes it (ADR-048 A3): from ruya-shell a set or a clear needs an admin
    /// signed in. Always an exact family (a test holds it), so the shell matches the key by
    /// equality and never parses one.
    pub admin_only: bool,
}

impl Family {
    fn matches(&self, key: &str) -> bool {
        match self.form {
            Form::Exact => key == self.key,
            Form::Param { prefix, valid } => key.strip_prefix(prefix).is_some_and(valid),
        }
    }

    /// Is this family one exact key (no parameter)?
    pub fn is_exact(&self) -> bool {
        matches!(self.form, Form::Exact)
    }
}

/// The family of one ROM by its primary hash, the keys capped per (profile, app) (`store.rs`).
pub const ROM: &str = "rom.<sha1>";
/// The ROM Manager's own capability (admin only).
pub const ROMS_MANAGE: &str = "roms.manage";

/// Every family, in the order ListCapabilities lists them.
pub const FAMILIES: &[Family] = &[
    // Lifecycle tells an app only about itself (ADR-022, lead-44): allowed while unset.
    Family {
        key: "lifecycle",
        form: Form::Exact,
        unset: Unset::Allow,
        admin_only: false,
    },
    Family {
        key: ROM,
        form: Form::Param {
            prefix: "rom.",
            valid: valid_sha1,
        },
        unset: Unset::Ask,
        admin_only: false,
    },
    // `all` and `manage` are no system ids (ruya-ids), so these three never overlap.
    Family {
        key: "roms.<system>",
        form: Form::Param {
            prefix: "roms.",
            valid: valid_system_id,
        },
        unset: Unset::Ask,
        admin_only: false,
    },
    Family {
        key: "roms.all",
        form: Form::Exact,
        unset: Unset::Ask,
        admin_only: false,
    },
    Family {
        key: ROMS_MANAGE,
        form: Form::Exact,
        unset: Unset::Ask,
        admin_only: true,
    },
];

/// The family of `key`, `None` when it is no capability key. The only place a key is read.
pub fn family(key: &str) -> Option<&'static Family> {
    if key.len() > crate::limits::MAX_CAPABILITY {
        return None;
    }
    FAMILIES.iter().find(|f| f.matches(key))
}

/// Is `key` one ROM's (`rom.<sha1>`), a key the per-app cap counts?
pub fn is_rom_key(key: &str) -> bool {
    family(key).is_some_and(|f| f.key == ROM)
}

/// The state of `key` for a stored `choice`; a key that is no family's is denied (fail closed).
pub fn state_of(key: &str, choice: Option<bool>) -> State {
    match family(key) {
        Some(f) => State::of(choice, f.unset),
        None => State::Deny,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SHA1: &str = "0123456789abcdef0123456789abcdef01234567";

    #[test]
    fn every_family_has_valid_keys() {
        let rom = format!("rom.{SHA1}");
        for (key, family_key) in [
            ("lifecycle", "lifecycle"),
            (rom.as_str(), ROM),
            ("roms.snes", "roms.<system>"),
            ("roms.ps_2", "roms.<system>"),
            ("roms.allx", "roms.<system>"),
            ("roms.all", "roms.all"),
            ("roms.manage", ROMS_MANAGE),
        ] {
            assert_eq!(family(key).map(|f| f.key), Some(family_key), "{key}");
        }
        let longest = format!("roms.{}", "x".repeat(32));
        assert!(family(&longest).is_some(), "the longest system id fits");
    }

    #[test]
    fn malformed_keys_are_no_capability() {
        for bad in [
            String::new(),
            format!("rom.{}", &SHA1[..39]),
            format!("rom.{SHA1}0"),
            format!("rom.{}", SHA1.to_uppercase()),
            format!("rom.{}g", &SHA1[..39]),
            "rom.".to_owned(),
            "roms.".to_owned(),
            "roms.ALL".to_owned(),
            "roms.Snes".to_owned(),
            "roms.ps-2".to_owned(),
            format!("roms.{}", "x".repeat(33)),
            "bios.psx".to_owned(),
            "Lifecycle".to_owned(),
            "lifecycle ".to_owned(),
            "captures".to_owned(),
            "roms".to_owned(),
            "rom".to_owned(),
            "roms.all.x".to_owned(),
        ] {
            assert!(family(&bad).is_none(), "{bad:?}");
        }
    }

    #[test]
    fn unset_is_allow_for_lifecycle_and_ask_for_the_rom_families() {
        assert_eq!(state_of("lifecycle", None), State::Allow);
        assert_eq!(state_of("lifecycle", Some(false)), State::Deny);
        for key in [
            format!("rom.{SHA1}"),
            "roms.snes".into(),
            "roms.all".into(),
            "roms.manage".into(),
        ] {
            assert_eq!(
                state_of(&key, None),
                State::Ask,
                "{key}: unset is never a silent no"
            );
            assert_eq!(state_of(&key, Some(true)), State::Allow);
            assert_eq!(state_of(&key, Some(false)), State::Deny);
        }
        assert_eq!(state_of("captures", None), State::Deny, "no family: closed");
        assert_eq!(state_of("captures", Some(true)), State::Deny);
    }

    #[test]
    fn only_roms_manage_is_admin_only_and_admin_only_families_are_exact() {
        let admin: Vec<&str> = FAMILIES
            .iter()
            .filter(|f| f.admin_only)
            .map(|f| f.key)
            .collect();
        assert_eq!(admin, [ROMS_MANAGE]);
        assert!(FAMILIES
            .iter()
            .filter(|f| f.admin_only)
            .all(Family::is_exact));
    }

    #[test]
    fn the_cap_counts_one_roms_keys_only() {
        assert!(is_rom_key(&format!("rom.{SHA1}")));
        for other in ["roms.snes", "roms.all", "lifecycle", "rom.x"] {
            assert!(!is_rom_key(other), "{other}");
        }
    }

    #[test]
    fn every_key_fits_the_argument_limit() {
        assert!(format!("rom.{SHA1}").len() <= crate::limits::MAX_CAPABILITY);
        assert!(
            format!("roms.{}", "x".repeat(ruya_ids::MAX_SYSTEM_ID)).len()
                <= crate::limits::MAX_CAPABILITY
        );
    }
}
