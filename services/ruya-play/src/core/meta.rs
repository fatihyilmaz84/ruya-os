//! The service's own copy of a package's root files and runner files (RUY-828, RUY-1341, 05 §7.3).
//!
//! The helper writes `play.json`, `play.files`, `play.sig` and `store.sig` into `<scratch>/meta/`
//! exactly as it read them, and the `runner.json` of each bundled copy at its package path below
//! `meta/` (the files [`runner_files`] names, hashed against the table as it copied them). The
//! service reads each of them back once, through folder handles and bounded by the format's
//! limits, and wraps them in a [`MetaSource`]: a [`Source`] whose listing is the root files plus
//! what `play.files` lists (files and folders; links are data, never entries) and that opens
//! exactly those files, so `ruya_play_trust::inspect` and `ruya_play_format::validate` (step 4b
//! included) run on the service's side over these bytes alone, with the service's key records,
//! blocklist and installed builds. A runner file must have the size and SHA-256 its table entry
//! lists, or the helper's copy changed (`staging.changed`); the signature over `play.files` then
//! covers it. The package itself is never opened here; the listing of the real container was the
//! helper's to check.

use crate::core::codes;
use crate::core::staging::Dir;
use crate::core::unpack::{open_parent, staging_problem};
use ruya_play_format::limits::{
    MAX_MANIFEST_BYTES, MAX_RUNNER_JSON_BYTES, MAX_TABLE_BYTES, ROOT_FILES,
};
use ruya_play_format::manifest::parse_manifest;
use ruya_play_format::path::check_path;
use ruya_play_format::problem::Problems;
use ruya_play_format::runner::runner_files;
use ruya_play_format::sha256_hex;
use ruya_play_format::table::{parse_table, TableIndex};
use ruya_play_format::{Entry, EntryKind, FileEntry, Problem, Source};
use ruya_play_trust::envelope::MAX_SIG_FILE_BYTES;
use std::collections::{BTreeMap, BTreeSet};
use std::io::{self, Cursor, Read};

fn limit(name: &str) -> u64 {
    match name {
        "play.json" => MAX_MANIFEST_BYTES,
        "play.files" => MAX_TABLE_BYTES,
        _ => MAX_SIG_FILE_BYTES as u64,
    }
}

/// The root files and the runner files as the service read them, as a package source without
/// payload.
#[derive(Debug, Clone)]
pub struct MetaSource {
    roots: BTreeMap<String, Vec<u8>>,
    /// Each bundled copy's `runner.json`, by package path, checked against the table.
    runners: BTreeMap<String, Vec<u8>>,
    entries: Vec<Entry>,
}

impl MetaSource {
    /// Read the root files in `meta` (each at most its limit plus one byte, so a file that is too
    /// big stays too big; a link or a special file is `staging.changed`), then the runner files
    /// of the bundled copies the manifest and the table name ([`runner_files`]).
    pub fn read(meta: &Dir) -> Result<MetaSource, Problem> {
        let mut roots = BTreeMap::new();
        for name in ROOT_FILES {
            let file = match meta.open_file(name) {
                Ok(f) => f,
                Err(e) if e.kind() == io::ErrorKind::NotFound => continue,
                Err(e) => return Err(staging_problem(name, &e)),
            };
            let mut bytes = Vec::new();
            file.take(limit(name) + 1)
                .read_to_end(&mut bytes)
                .map_err(|e| staging_problem(name, &e))?;
            roots.insert(name.to_string(), bytes);
        }
        let mut entries: Vec<Entry> = roots
            .iter()
            .map(|(name, bytes)| Entry {
                path: name.clone(),
                kind: EntryKind::File,
                size: bytes.len() as u64,
            })
            .collect();
        let mut runners = BTreeMap::new();
        if let Some(table) = roots.get("play.files") {
            let mut problems = Problems::new();
            let files = parse_table(table, &mut problems);
            // A table that does not parse lists nothing: `validate` reports it from the bytes.
            if problems.is_empty() {
                entries.extend(listing_of(&files));
                runners = read_runners(meta, roots.get("play.json"), &files)?;
            }
        }
        Ok(MetaSource {
            roots,
            runners,
            entries,
        })
    }

    /// The bytes of a root file.
    pub fn root(&self, name: &str) -> Option<&[u8]> {
        self.roots.get(name).map(Vec::as_slice)
    }

    /// The SHA-256 of every root file, for the install request's `expect`.
    pub fn digests(&self) -> BTreeMap<String, String> {
        self.roots
            .iter()
            .map(|(n, b)| (n.clone(), sha256_hex(b)))
            .collect()
    }
}

/// The runner files of the package whose `play.json` is `manifest` and whose parsed table is
/// `files`, read from `meta`. Which files is the format's rule ([`runner_files`]) over the manifest
/// as it parses: `official` here only lifts the reserved-id rules, so an official package's files
/// are read too, and a manifest that does not parse reads none (`validate` then refuses it from
/// the bytes before step 4b, which would read them).
fn read_runners(
    meta: &Dir,
    manifest: Option<&Vec<u8>>,
    files: &[FileEntry],
) -> Result<BTreeMap<String, Vec<u8>>, Problem> {
    let mut out = BTreeMap::new();
    let Some(bytes) = manifest else {
        return Ok(out);
    };
    let index = TableIndex::new(files);
    let Some(manifest) = parse_manifest(bytes, files, &index, true, &mut Problems::new()) else {
        return Ok(out);
    };
    for entry in runner_files(&manifest, &index) {
        if let FileEntry::File {
            path, size, sha256, ..
        } = entry
        {
            out.insert(path.clone(), read_runner(meta, path, *size, sha256)?);
        }
    }
    Ok(out)
}

/// One runner file the helper copied to `meta/<path>`: a plain relative path, at most
/// [`MAX_RUNNER_JSON_BYTES`] read, with the table's size and SHA-256.
fn read_runner(meta: &Dir, path: &str, size: u64, sha256: &str) -> Result<Vec<u8>, Problem> {
    check_path(path).map_err(|(code, message)| Problem::new(code, path, message))?;
    let open = open_parent(meta, path).and_then(|(dir, leaf)| dir.open_file(leaf));
    let file = match open {
        Ok(f) => f,
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            return Err(Problem::new(
                codes::STAGING_CHANGED,
                path,
                "The helper did not hand over this runner.json.",
            ))
        }
        Err(e) => return Err(staging_problem(path, &e)),
    };
    let mut bytes = Vec::new();
    file.take(MAX_RUNNER_JSON_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| staging_problem(path, &e))?;
    if bytes.len() as u64 != size || sha256_hex(&bytes) != sha256 {
        return Err(Problem::new(
            codes::STAGING_CHANGED,
            path,
            "The runner.json the helper handed over is not the one play.files lists (its size or SHA-256 changed).",
        ));
    }
    Ok(bytes)
}

/// The container listing a package with exactly this table has: its files, its folders and every
/// folder on the way; no links.
fn listing_of(files: &[FileEntry]) -> Vec<Entry> {
    let mut dirs = BTreeSet::new();
    let mut out = Vec::new();
    for f in files {
        let path = f.path();
        let mut at = 0;
        while let Some(i) = path[at..].find('/') {
            dirs.insert(path[..at + i].to_string());
            at += i + 1;
        }
        match f {
            FileEntry::File { size, .. } => out.push(Entry {
                path: path.to_string(),
                kind: EntryKind::File,
                size: *size,
            }),
            FileEntry::Dir { .. } => {
                dirs.insert(path.to_string());
            }
            FileEntry::Link { .. } => {}
        }
    }
    out.extend(dirs.into_iter().map(|path| Entry {
        path,
        kind: EntryKind::Dir,
        size: 0,
    }));
    out
}

impl Source for MetaSource {
    fn entries(&self) -> Result<Vec<Entry>, Vec<Problem>> {
        Ok(self.entries.clone())
    }

    fn open(&self, path: &str) -> io::Result<Box<dyn Read + '_>> {
        match self.roots.get(path).or_else(|| self.runners.get(path)) {
            Some(bytes) => Ok(Box::new(Cursor::new(bytes.as_slice()))),
            None => Err(io::Error::new(
                io::ErrorKind::NotFound,
                "the service holds the root files and the runner files only",
            )),
        }
    }
}
