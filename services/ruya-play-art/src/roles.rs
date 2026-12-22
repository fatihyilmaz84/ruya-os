//! The pictures the Library shows and did not make (ADR-063 point 4): a closed list of roles, each
//! with its own limits. `ruya-artvet` vets a picture by its role ([`crate::vet_role`]); its client
//! knows the limits, so it sends nothing that is over them and takes nothing back that is.

/// What a Library picture is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Role {
    /// An installed Flatpak's icon: a square PNG, exported by the app or cached by AppStream.
    FlatpakIcon,
}

/// What a role's picture may be, and what comes out.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Limits {
    /// The largest source file, in bytes.
    pub max_bytes: usize,
    /// The shortest accepted side of the source, in pixels.
    pub min_side: u32,
    /// The longest accepted side of the source, in pixels.
    pub max_side: u32,
    /// The longest side of the WebP that comes out; a larger source is scaled down, none up.
    pub out_side: u32,
    /// The largest WebP that may come out, in bytes.
    pub max_webp: usize,
}

const MIB: usize = 1024 * 1024;

impl Role {
    /// Every role.
    pub const ALL: [Role; 1] = [Role::FlatpakIcon];

    /// The role's word on the wire and in a log.
    pub fn name(self) -> &'static str {
        match self {
            Role::FlatpakIcon => "flatpak-icon",
        }
    }

    pub fn from_name(name: &str) -> Option<Role> {
        Role::ALL.into_iter().find(|r| r.name() == name)
    }

    /// The version of the role's rule. Raise it with any change of what comes out for the same
    /// source: it is part of a cached picture's key (ADR-063 point 5), so the old ones are made
    /// again.
    pub fn rule_version(self) -> u32 {
        match self {
            Role::FlatpakIcon => 1,
        }
    }

    pub fn limits(self) -> Limits {
        match self {
            // Icons of 128 to 512 px are the usual ones; 512 x 512 RGBA is 1 MiB before the
            // lossless WebP, which the cap doubles.
            Role::FlatpakIcon => Limits {
                max_bytes: 2 * MIB,
                min_side: 128,
                max_side: 1024,
                out_side: 512,
                max_webp: 2 * MIB,
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::peak_decode_bytes;

    #[test]
    fn every_role_has_its_own_name_and_reads_back() {
        for role in Role::ALL {
            assert_eq!(Role::from_name(role.name()), Some(role));
            assert!(role
                .name()
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b == b'-'));
        }
        for name in ["", "icon", "Flatpak-icon", "flatpak-icon "] {
            assert_eq!(Role::from_name(name), None, "{name:?}");
        }
    }

    /// ADR-063 point 4: with the helper's MemoryMax=512M there is room for the source, the WebP
    /// and the process.
    #[test]
    fn every_roles_worst_case_fits_the_helpers_memory() {
        for role in Role::ALL {
            let l = role.limits();
            let peak = peak_decode_bytes(l.max_side, l.max_side);
            assert!(peak < 448 * MIB as u64, "{}: {peak}", role.name());
            assert!(l.min_side <= l.max_side && l.out_side <= l.max_side);
        }
    }
}
