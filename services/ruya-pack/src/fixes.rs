//! The one table of "how to fix it" lines, one per error code (and per code group). The codes
//! are the crates' own (`ruya-play-format`, `ruya-play-art`, `ruya-play-trust`) plus the few
//! `ruya-pack` adds. [`catalogue`] lists every known code with its line, so the developer guide's
//! error catalogue (RUY-105) is generated from here and never written by hand.

/// Codes `ruya-pack` adds to the crates' own.
pub mod codes {
    /// A copyleft or any bundled component has no licence text under `licences/`.
    pub const LICENCE_TEXT_MISSING: &str = "licence.text_missing";
    /// A copyleft bundled component has no `source_url` and no source under `licences/`.
    pub const LICENCE_SOURCE_MISSING: &str = "licence.source_missing";
    /// A real symbolic link in the source folder.
    pub const BUILD_SYMLINK: &str = "build.symlink";
    /// A symbolic link that cannot become a package link (absolute or leaving the folder).
    pub const BUILD_SYMLINK_UNSUPPORTED: &str = "build.symlink_unsupported";
    /// `play.sig` or `store.sig` in the source folder was left out of the build.
    pub const BUILD_SIGNATURE_DROPPED: &str = "build.signature_dropped";
    /// The output would overwrite the source folder or a file inside it.
    pub const BUILD_OUTPUT_INSIDE: &str = "build.output_inside";
    /// A file or zip over 4 GiB cannot be copied to a FAT32 drive.
    pub const SIZE_FAT32: &str = "size.fat32";
    /// A Windows package starts a 32-bit program without `permissions.multiarch`.
    pub const RUN_NEEDS_MULTIARCH: &str = "run.needs_multiarch";
    /// A Windows package asks `permissions.platform`, which nothing under Wine uses.
    pub const RUN_PLATFORM_UNUSED: &str = "run.platform_unused";
    /// `init` found files already in the folder.
    pub const INIT_NOT_EMPTY: &str = "init.not_empty";
    /// The command line is wrong.
    pub const USAGE: &str = "usage.error";
    /// A file could not be read or written.
    pub const IO: &str = "io.error";
    /// The key file or `RUYA_PACK_KEY` is not a key.
    pub const KEY_INVALID: &str = "key.invalid";
    /// No key was given.
    pub const KEY_MISSING: &str = "key.missing";
    /// `--rotate-from` names the signing key itself.
    pub const KEY_SAME: &str = "key.same";
    /// A key file would be overwritten.
    pub const KEY_EXISTS: &str = "key.exists";
    /// A runner needed by the package is not in the list given on the command line.
    pub const RESOLVE_NOT_CHECKED: &str = "resolve.not_checked";
    /// The console's import takes the file for no game.
    pub const ROM_NOT_A_GAME: &str = "rom.not_a_game";
    /// The console's import refuses the file or the set (its own problem name in the message).
    pub const ROM_REFUSED: &str = "rom.refused";
    /// The hash is a packed file's (a CHD, a CSO, ...), which matches no other copy of the disc.
    pub const ROM_PACKED: &str = "rom.packed";
    /// A game of an archive has the hash of one before it.
    pub const ROM_DUPLICATE: &str = "rom.duplicate";
    /// The file does not tell which system it is for; the player chooses one on the console.
    pub const ROM_NO_SYSTEM: &str = "rom.no_system";
    /// The file whose hash is the game's is empty.
    pub const ROM_EMPTY: &str = "rom.empty";
    /// An archive unpacks to more than the tool writes to the temporary folder.
    pub const ROM_SCRATCH_FULL: &str = "rom.scratch_full";

    /// Every code of this module.
    pub const ALL: &[&str] = &[
        LICENCE_TEXT_MISSING,
        LICENCE_SOURCE_MISSING,
        BUILD_SYMLINK,
        BUILD_SYMLINK_UNSUPPORTED,
        BUILD_SIGNATURE_DROPPED,
        BUILD_OUTPUT_INSIDE,
        SIZE_FAT32,
        RUN_NEEDS_MULTIARCH,
        RUN_PLATFORM_UNUSED,
        INIT_NOT_EMPTY,
        USAGE,
        IO,
        KEY_INVALID,
        KEY_MISSING,
        KEY_EXISTS,
        KEY_SAME,
        RESOLVE_NOT_CHECKED,
        ROM_NOT_A_GAME,
        ROM_REFUSED,
        ROM_PACKED,
        ROM_DUPLICATE,
        ROM_NO_SYSTEM,
        ROM_EMPTY,
        ROM_SCRATCH_FULL,
    ];
}

/// What [`fix_for`] says for a code nobody wrote a line for.
pub const FALLBACK: &str = "See the developer guide's error catalogue for this code.";

/// Exact codes first, then groups (`group.`) as the fallback inside a family of codes.
const FIXES: &[(&str, &str)] = &[
    // pack's own
    ("licence.text_missing", "Add the licence text of the bundled component as a file under licences/ whose name or folder names the component or the licence (licences/wine-LGPL-2.1.txt)."),
    ("licence.source_missing", "Set bundled.source_url to where the source of the bundled code can be downloaded, or ship the source as a file under sources/."),
    ("build.symlink", "Remove the link, or build with --links-as-data to record a relative link inside the folder in play.files."),
    ("build.symlink_unsupported", "Make the link relative and keep its target inside the same top-level folder, or replace it with a copy of the file."),
    ("build.signature_dropped", "Run ruya-pack sign on the new package: a signature covers play.files, which the build just wrote."),
    ("build.output_inside", "Choose an output file outside the package folder with -o."),
    ("size.fat32", "Format the USB drive as exFAT: FAT32 cannot hold a file of 4 GiB or more."),
    ("run.platform_unused", "Take permissions.platform out of play.json: nothing in a Windows game talks to the console's door, and the player is told it does."),
    ("run.needs_multiarch", "Set permissions.multiarch to true in play.json, or ship the 64-bit program: the console's sandbox kills 32-bit code without that permission."),
    ("init.not_empty", "Choose an empty or new folder, or pass --force to add the skeleton files that are missing."),
    ("usage.error", "Run ruya-pack --help for the commands and options."),
    ("io.error", "Check that the path exists, that you may read it, and that the disk is not full."),
    ("key.invalid", "Use a key file made by ruya-pack keygen (header ruyaos-play-key-v1), or RUYA_PACK_KEY holding its base64 line."),
    ("key.missing", "Pass --key <file> or set RUYA_PACK_KEY; make a key with ruya-pack keygen <name>."),
    ("key.same", "Rotate from the previous key: --rotate-from takes the old key file, --key the new one."),
    ("key.exists", "Choose another name, or pass --force to replace the key (the old key is gone for good)."),
    ("resolve.not_checked", "Pass --system-wine <version> (or --system-proton-ge, --system-runner family=version) to check the dry run."),
    ("resolve.no_system_runner", "Give the component a bundled copy and source prefer-system or newest, or accept that the installer fetches the runner."),
    ("resolve.system_too_old", "Lower min if the older runner works, or bundle a copy and use source prefer-system or newest."),
    ("resolve.system_too_new", "Raise max_major once you tested the newer runner, or bundle a copy so the fence has a fallback."),
    ("resolve.no_bundled", "Add the bundled block (path, version, licence) and the files under components/, or choose source system."),
    // rom-hash
    ("rom.not_a_game", "Name a dump of a system the console knows, with its usual file extension; for a disc in tracks, name its .cue, .gdi or .m3u."),
    ("rom.refused", "Give the import what the message names: a set needs every file it lists next to it, and an archive must be whole, unencrypted and hold no other archive."),
    ("rom.packed", "Also list the hash of an unpacked copy, if there is one (cue, gdi, iso, adf): run rom-hash on that copy."),
    ("rom.duplicate", "Nothing to do: dumps takes each hash once, and games has it."),
    ("rom.empty", "Name a whole dump: an empty file is a failed copy or a placeholder."),
    ("rom.scratch_full", "Unpack the archive yourself and run rom-hash on the file in it, or on its cue, gdi or m3u: that writes no temporary file."),
    ("rom.no_system", "Write the game's system into requires.rom yourself, as a system id of the console's systems.toml."),
    // runner.json of a bundled copy (05 section 6.2.1)
    ("runner.format_too_new", "Install a newer ruya-pack; the bundled runner's runner.json uses a newer format than the tool knows."),
    ("runner.kind_mismatch", "Set kind in runner.json to the component's type, or bundle the runner under a component of its own type."),
    ("runner.entry_missing", "Put the program the runner is started through into its folder (runner.json's entry; without runner.json bin/wine and bin/wineserver for Wine, proton for Proton), or correct the path in entry."),
    ("runner.entry_invalid", "Write each entry as a plain relative path inside the runner's folder, such as bin/wine: no .. and no leading /."),
    ("runner.not_a_file", "Make runner.json a regular file in the runner's folder; a link or a folder of that name is refused."),
    ("runner.too_big", "runner.json holds metadata only; keep it under 64 KiB."),
    ("runner.not_utf8", "Save runner.json as UTF-8."),
    ("runner.invalid_json", "Fix the JSON syntax of runner.json; check commas and quotes."),
    ("runner.missing_field", "Add the key the message names; runner.json needs format, family, kind, version and arch, and entry for Wine and Proton."),
    ("runner.unknown_key", "Remove the key; runner.json accepts only format, family, kind, version, arch, entry, capabilities, licence and source_url."),
    // format
    ("format.too_new", "Install a newer ruya-pack; this package uses a newer format than the tool knows."),
    ("package.no_manifest", "Add play.json at the root of the package (ruya-pack init writes a skeleton)."),
    ("package.no_table", "Run ruya-pack build to write play.files."),
    ("package.extra_file", "Run ruya-pack build again: play.files must list every file."),
    ("package.extra_dir", "Run ruya-pack build again: play.files must list every folder that is empty."),
    ("package.missing_file", "Restore the file or run ruya-pack build again to rewrite play.files."),
    ("package.missing_dir", "Restore the folder or run ruya-pack build again to rewrite play.files."),
    ("package.size_mismatch", "The file changed after play.files was written; run ruya-pack build again."),
    ("package.hash_mismatch", "The file changed after play.files was written; run ruya-pack build again."),
    ("package.kind_mismatch", "A file and a folder swapped places; run ruya-pack build again."),
    ("package.root_kind", "play.json, play.files, play.sig and store.sig must be regular files."),
    ("package.read_failed", "Check that you may read the file and that the disk is healthy."),
    ("entry.symlink", "Remove the link, or build with --links-as-data to record it in play.files as a package link."),
    ("entry.hardlink", "Replace the hard link with a separate copy of the file."),
    ("entry.device", "Remove the device file; a package holds only regular files and folders."),
    ("entry.special", "Remove the special file (FIFO, socket); a package holds only regular files and folders."),
    ("path.case_collision", "Rename one of the files: names must differ by more than letter case (exFAT and Wine ignore case)."),
    ("path.traversal", "Remove the .. part from the path; every path stays inside the package."),
    ("path.reserved_name", "Rename the file: names like CON, NUL or COM1 cannot exist on Windows drives."),
    ("path.not_nfc", "Rename the file with its characters in Unicode normal form C (NFC)."),
    ("path.trailing_dot_space", "Remove the trailing dot or space from the name."),
    ("path.invalid_utf8", "Rename the file so its name is valid UTF-8."),
    ("id.invalid", "Use a reverse-DNS id such as com.example.mygame: three or more parts, letters, digits, _ and -, no part starting with a digit."),
    ("id.reserved", "Choose an id of your own; org.ruyaos. and play. are for the Official tier."),
    ("id.flatpak_invalid", "Use - only in the last part of the id, and keep it under 255 bytes."),
    ("lang.missing_en", "Add an \"en\" text next to the other languages."),
    ("url.not_https", "Use an https:// address."),
    ("art.missing", "Add the file listed in play.json to the package, or remove the entry."),
    ("art.extension", "Use .png, .jpg, .jpeg or .webp for images and .webm or .mp4 for video."),
    ("art.too_small", "Replace the image with one at least as large as the slot needs (icon 512x512, hero 1920x1080, cover 600x900, screenshots 1280x720)."),
    ("art.aspect_ratio", "Crop the image to the slot's shape (icon 1:1, hero and screenshots 16:9, cover 2:3)."),
    ("art.animated", "Use a still image; animation belongs in the preview video."),
    ("art.svg", "Export the image as PNG, JPEG or WebP; SVG is not accepted."),
    ("art.corrupt", "Export the image again from your editor; the file cannot be decoded."),
    ("art.colour_profile", "Export the image as sRGB (or with an RGB ICC profile)."),
    ("art.format_unsupported", "Use PNG, JPEG or WebP."),
    ("art.magic_mismatch", "The file's contents do not match its extension; export it again in the format its name says."),
    ("art.no_screenshots", "Add a screenshot, or remove the empty screenshots list."),
    ("art.too_many_screenshots", "Keep at most 20 screenshots."),
    ("art.file_too_large", "Make the file smaller: icon and logo 2 MB, cover and screenshots 4 MB, hero 8 MB."),
    ("art.dimensions_too_large", "Scale the image below 16384 pixels each way and 100 megapixels."),
    ("video.container_not_allowed", "Use a WebM or MP4 container."),
    ("video.codec_not_allowed", "Encode with VP9 or AV1 (WebM) or H.264 (MP4) and a supported audio codec."),
    ("video.too_long", "Shorten the video."),
    ("video.resolution_too_large", "Scale the video down to 1080p."),
    ("video.bitrate_too_high", "Re-encode the video at a lower bitrate."),
    ("video.frame_rate_too_high", "Re-encode the video at 60 frames per second or less."),
    // trust
    ("sig.play_json_changed", "play.json changed after signing; run ruya-pack sign again."),
    ("sig.play_files_changed", "play.files changed after signing; run ruya-pack sign again."),
    ("sig.rotations_changed", "Run ruya-pack sign again; do not edit play.sig by hand."),
    ("sig.bad_signature", "Run ruya-pack sign again with your key; do not edit play.sig by hand."),
    ("sig.wrong_id", "Sign this package, not a copy of another package's play.sig."),
    ("sign.id_invalid", "Fix the id in play.json and sign again. Use a reverse-DNS id such as com.example.mygame: three or more parts, letters, digits, _ and -, no part starting with a digit, and - only in the last part."),
    ("sig.wrong_build", "Run ruya-pack sign again after changing build."),
    ("ceiling.refused", "Remove the high-risk permission, or sign the package with a developer key."),
    ("trust.needs_developer_mode", "Sign the package (ruya-pack sign), or turn on developer mode on the console."),
    // groups
    ("format.", "Fix play.json as described; the schema is in api/play/play.schema.json."),
    ("json.", "Remove the repeated key from the JSON."),
    ("run.lib_i386_reserved", "Move the files out of lib/i386-linux-gnu/ (for example below payload/): a wine or proton package gets the runtime's 32-bit libraries mounted there."),
    ("run.writable_path", "Write each run.writable folder as the payload/ folder the table lists (same letter case), not the root, with no link on the way or below it."),
    ("run.writable_overlap", "List each writable folder once, and none inside another; the outer folder already covers the inner one."),
    ("run.writable_too_large", "Keep run.writable to the folders the game writes into: the files below them add up to at most 2 GiB."),
    ("run.writable_too_many_files", "Keep run.writable to the folders the game writes into: the files below them number at most 16384."),
    ("run.game_placeholder_without_writable", "List the folders the game writes into in run.writable, or use ${payload} and prefix:, data: or config: instead of ${game} and game:."),
    ("run.writable_needs_game", "With run.writable, start run.command[0] with ${game}/ and set run.cwd to a path that starts with ${game}."),
    ("run.rom_placeholder_without_requires", "Name the game whose ROM ${rom} is in requires.rom, or take ${rom} out of the commands."),
    ("run.exit_code", "Declare exit codes 1 to 124 as plain digits (\"42\", not \"042\"): 0 is always a normal end, and 125 and above are the console's."),
    ("run.", "Fix the run block of play.json (05 section 6.3)."),
    ("manifest.", "Fix play.json: it must be one UTF-8 JSON object of at most 1 MiB, nested at most 12 deep."),
    ("value.", "Use one of the values the message lists."),
    ("list.", "Shorten the list or remove the repeated entry."),
    ("id.", "Fix the package id."),
    ("name.", "Choose another name; system-like names are for the Official tier."),
    ("text.empty", "Write at least one visible character, or leave the field out."),
    ("text.marks", "Put each combining mark on a character, at most 6 in a row; others are drawn over other text. The dotted circle U+25CC carries a mark shown alone."),
    ("text.zero_width", "Remove the invisible character; a joiner (U+200C, U+200D) may only stand between two visible characters, a variation selector only directly after one. The guide's Text section lists other spellings."),
    ("text.private_use", "Remove the character: private use characters and noncharacters mean something in one font only."),
    ("text.", "Write plain text: no markup, no links, no control or invisible characters."),
    ("lang.", "Use BCP-47 language tags such as en, tr or pt-BR, at most 30."),
    ("url.", "Use a plain https:// address."),
    ("requirements.", "Set requirements.arch to x86_64."),
    ("permissions.", "Use only the permission keys of 05 section 8; remove the unknown one."),
    ("requires.sha1_invalid", "Write each SHA-1 as its 40 hex digits in lower case, as sha1sum prints it."),
    ("requires.system_invalid", "Use a system id of the console's systems.toml, such as nes or chip8."),
    ("requires.system_unknown", "Use a system id of the console's systems.toml, such as nes or chip8: the console has no ROMs of another."),
    ("requires.", "Fix requires in play.json (05 section 4.1): one rom entry with system, name and dumps, and nothing else; dumps is 1 to 16 objects with a distinct sha1 each and an optional label and size."),
    ("component.", "Fix the components block of play.json (05 section 6.2)."),
    ("env.", "Remove or rename the environment variable; the console sets its own."),
    ("prefix.", "Fix run.prefix; the launcher creates dosdevices itself."),
    ("art.", "Fix the image as the message says."),
    ("data.", "Use a prefix:, data:, config: or game: path inside the package's own data."),
    ("path.", "Rename the file or folder so its path follows 05 section 4.2."),
    ("entry.", "Remove the entry; a package holds only regular files and folders."),
    ("table.reserved_top_level", "Move the contents below another folder (for example payload/): .ref, launcher, runners and share at the top of a package belong to the console."),
    ("table.", "Run ruya-pack build to write play.files again; do not edit it by hand."),
    ("link.", "Fix the link: relative target, inside the same top-level folder, at most 8 hops, no loop."),
    ("package.", "Run ruya-pack build to write play.files again."),
    ("problems.", "Fix the problems listed first, then run the command again."),
    ("zip.", "Build the zip with ruya-pack build; other zip tools may write what the console refuses."),
    ("folder.", "Check the folder: names must be UTF-8 and the folder must be readable and under the entry limit."),
    ("video.", "Fix the video as the message says (05 section 5)."),
    ("sig.", "Run ruya-pack sign again."),
    ("store_sig.", "Remove store.sig; only the store writes it."),
    ("rotation.", "Rotate with ruya-pack sign --rotate-from <old key file>, from the key the console last saw."),
    ("trust.", "Sign the package with your developer key."),
    ("revoked.", "This package, key or runner is on the revocation list; do not distribute it."),
    ("blocklist.", "The console's blocklist is not the tool's business; update the console."),
    ("state.", "The console's trust state is damaged; this is not a package problem."),
    ("resolve.", "Check the components block against the runners the console has."),
    ("runner.", "Fix the bundled runner's runner.json as the message says (05 section 6.2.1); the schema is in api/play/runner.schema.json."),
    ("licence.", "Fix the licence duty of the bundled component (05 section 6.2)."),
    ("build.", "Fix the source folder as the message says, then build again."),
    ("key.", "Check the key file or RUYA_PACK_KEY."),
    ("size.", "Reduce the size or choose exFAT for the drive."),
];

/// The one-line fix for `code`: the exact entry, else its group's, else [`FALLBACK`].
pub fn fix_for(code: &str) -> &'static str {
    if let Some((_, fix)) = FIXES.iter().find(|(c, _)| *c == code) {
        return fix;
    }
    let group = code.split_once('.').map(|(g, _)| format!("{g}."));
    group
        .and_then(|g| FIXES.iter().find(|(c, _)| *c == g).map(|(_, f)| *f))
        .unwrap_or(FALLBACK)
}

/// Codes of `ruya-play-art` (its crate has no list).
pub const ART_CODES: &[&str] = &[
    ruya_play_art::codes::NOT_A_FILE,
    ruya_play_art::codes::FILE_TOO_LARGE,
    ruya_play_art::codes::IO,
    ruya_play_art::codes::SVG,
    ruya_play_art::codes::MAGIC_MISMATCH,
    ruya_play_art::codes::FORMAT_UNSUPPORTED,
    ruya_play_art::codes::ANIMATED,
    ruya_play_art::codes::CORRUPT,
    ruya_play_art::codes::DIMENSIONS_TOO_LARGE,
    ruya_play_art::codes::TOO_SMALL,
    ruya_play_art::codes::ASPECT_RATIO,
    ruya_play_art::codes::COLOUR_PROFILE,
    ruya_play_art::codes::ICC_TOO_LARGE,
    ruya_play_art::codes::TOO_MANY_SCREENSHOTS,
    ruya_play_art::codes::VIDEO_NOT_A_FILE,
    ruya_play_art::codes::VIDEO_IO,
    ruya_play_art::codes::VIDEO_FILE_TOO_LARGE,
    ruya_play_art::codes::CONTAINER_NOT_ALLOWED,
    ruya_play_art::codes::HEADER_INVALID,
    ruya_play_art::codes::NO_VIDEO_TRACK,
    ruya_play_art::codes::CODEC_NOT_ALLOWED,
    ruya_play_art::codes::SAMPLE_ENTRIES,
    ruya_play_art::codes::CONTENT_ENCODING,
    ruya_play_art::codes::TRACK_NOT_ALLOWED,
    ruya_play_art::codes::AUDIO_NOT_ALLOWED,
    ruya_play_art::codes::NO_DURATION,
    ruya_play_art::codes::TOO_LONG,
    ruya_play_art::codes::RESOLUTION_TOO_LARGE,
    ruya_play_art::codes::FRAME_RATE_TOO_HIGH,
    ruya_play_art::codes::BITRATE_TOO_HIGH,
];

/// Codes of the dry run (`ruya_play_format::resolve::Unresolved::code`).
pub const RESOLVE_CODES: &[&str] = &[
    "resolve.no_system_runner",
    "resolve.system_too_old",
    "resolve.system_too_new",
    "resolve.no_bundled",
];

/// Every code a command can print, with its fix line, sorted by code: the error catalogue.
pub fn catalogue() -> Vec<(&'static str, &'static str)> {
    let mut all: Vec<&'static str> = Vec::new();
    all.extend(ruya_play_format::codes::ALL);
    all.extend(ART_CODES);
    all.extend(ruya_play_trust::codes::ALL);
    all.extend(RESOLVE_CODES);
    all.extend(codes::ALL);
    all.sort_unstable();
    all.dedup();
    all.into_iter().map(|c| (c, fix_for(c))).collect()
}
