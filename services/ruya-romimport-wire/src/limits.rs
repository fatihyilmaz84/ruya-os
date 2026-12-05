//! The caps the wire checks; the helper's other limits (`ruya_romimport::limits`) stay with it.

/// The longest name component, in bytes (the one file-name rule's cap).
pub const MAX_NAME: usize = ruya_fs::MAX_FILE_NAME;
/// The longest path, in bytes: on the drive from its root, in an archive from the archive's root.
pub const MAX_PATH: usize = 1024;
/// Members of one entry (ADR-048 A10 point 3: a 99-track disc and its cue fit).
pub const MAX_MEMBERS: usize = ruya_ids::MAX_ENTRY_MEMBERS;
