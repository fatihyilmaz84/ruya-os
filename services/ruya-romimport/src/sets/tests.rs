use super::*;

/// A folder: (name, kind, size, descriptor text).
struct Folder(Vec<(String, ItemKind, u64, Option<Vec<u8>>)>);

impl Folder {
    fn new() -> Folder {
        Folder(Vec::new())
    }

    fn file(self, name: &str) -> Folder {
        self.sized(name, 0)
    }

    fn sized(mut self, name: &str, size: u64) -> Folder {
        self.0.push((name.to_owned(), ItemKind::File, size, None));
        self
    }

    fn text(mut self, name: &str, text: &str) -> Folder {
        self.0.push((
            name.to_owned(),
            ItemKind::File,
            text.len() as u64,
            Some(text.as_bytes().to_vec()),
        ));
        self
    }

    fn kind(mut self, name: &str, kind: ItemKind) -> Folder {
        self.0.push((name.to_owned(), kind, 0, None));
        self
    }

    fn items(&self) -> Vec<Item<'_>> {
        self.0
            .iter()
            .map(|(name, kind, size, text)| Item {
                name,
                kind: *kind,
                size: *size,
                text: text.as_deref().ok_or(Problem::SetBad),
            })
            .collect()
    }

    fn recognise(&self) -> Recognised {
        recognise(&self.items())
    }

    fn names(&self, idx: &[usize]) -> Vec<&str> {
        idx.iter().map(|&i| self.0[i].0.as_str()).collect()
    }

    fn name(&self, i: usize) -> &str {
        &self.0[i].0
    }
}

fn cue(files: &[(&str, &str)]) -> String {
    files
        .iter()
        .enumerate()
        .map(|(n, (f, mode))| {
            format!(
                "FILE \"{f}\" BINARY\n  TRACK {:02} {mode}\n    INDEX 01 00:00:00\n",
                n + 1
            )
        })
        .collect()
}

#[test]
fn a_cue_with_three_bins_is_one_set_whose_primary_is_the_first_data_track() {
    let f = Folder::new()
        .text(
            "Game.cue",
            &cue(&[
                ("Game (Track 1).bin", "AUDIO"),
                ("Game (Track 2).bin", "MODE2/2352"),
                ("Game (Track 3).bin", "AUDIO"),
            ]),
        )
        .file("Game (Track 1).bin")
        .file("Game (Track 2).bin")
        .file("Game (Track 3).bin")
        .file("Other.nes");
    let r = f.recognise();
    assert!(r.problems.is_empty());
    assert_eq!(r.sets.len(), 1);
    let set = &r.sets[0];
    assert_eq!(set.kind, SetKind::Cue);
    assert_eq!(
        f.names(&set.members),
        [
            "Game.cue",
            "Game (Track 1).bin",
            "Game (Track 2).bin",
            "Game (Track 3).bin"
        ]
    );
    assert_eq!(f.name(set.primary), "Game (Track 2).bin");
    // The tracks are never loose files of their own.
    assert_eq!(f.names(&r.loose), ["Other.nes"]);
}

#[test]
fn an_audio_only_cue_has_its_first_track_as_primary() {
    let f = Folder::new()
        .text("a.cue", &cue(&[("a1.bin", "AUDIO"), ("a2.bin", "AUDIO")]))
        .file("a1.bin")
        .file("a2.bin");
    let r = f.recognise();
    assert_eq!(f.name(r.sets[0].primary), "a1.bin");
}

/// A folder of `big.cue` and its `n` data tracks.
fn tracks(n: usize) -> Folder {
    let tracks: Vec<String> = (1..=n).map(|n| format!("t{n:03}.bin")).collect();
    let spec: Vec<(&str, &str)> = tracks.iter().map(|t| (t.as_str(), "MODE1/2352")).collect();
    let mut f = Folder::new().text("big.cue", &cue(&spec));
    for t in &tracks {
        f = f.file(t);
    }
    f
}

#[test]
fn a_99_track_disc_and_its_cue_are_100_members_and_fit() {
    let r = tracks(99).recognise();
    assert!(r.problems.is_empty());
    assert_eq!(r.sets[0].members.len(), 100);
}

#[test]
fn a_set_over_128_members_is_too_many_members() {
    let r = tracks(128).recognise();
    assert!(r.sets.is_empty());
    assert_eq!(r.problems, [(0, Problem::TooManyMembers)]);
    assert!(
        r.loose.is_empty(),
        "a refused set's tracks are not loose files"
    );
}

/// A gdi of `tracks`, each (is data, size); track n is `t<n>.bin`, or `t<n>.raw` for audio.
fn gdi(name: &str, tracks: &[(bool, u64)]) -> Folder {
    let mut text = format!("{}\n", tracks.len());
    let mut f = Folder::new();
    for (n, (data, size)) in tracks.iter().enumerate() {
        let (n, kind, ext) = match data {
            true => (n + 1, 4, "bin"),
            false => (n + 1, 0, "raw"),
        };
        text += &format!("{n} 0 {kind} 2352 \"{name} t{n}.{ext}\" 0\n");
        f = f.sized(&format!("{name} t{n}.{ext}"), *size);
    }
    f.text(&format!("{name}.gdi"), &text)
}

/// ADR-048 A26 point 3: the one track the dats list of a GD-ROM.
#[test]
fn a_gdi_is_one_set_whose_primary_is_its_largest_data_track() {
    let (data, audio) = (true, false);
    for (tracks, primary) in [
        // The usual disc: the high density area's one data track.
        (&[(data, 10), (audio, 5), (data, 900)][..], "g t3.bin"),
        // Its last track larger than the third.
        (
            &[(data, 10), (audio, 5), (data, 100), (audio, 5), (data, 900)],
            "g t5.bin",
        ),
        // Its last track smaller.
        (
            &[(data, 10), (audio, 5), (data, 900), (audio, 5), (data, 100)],
            "g t3.bin",
        ),
        // An audio track is never it.
        (&[(data, 10), (audio, 999), (data, 20)], "g t3.bin"),
        // The first on a tie.
        (&[(data, 10), (audio, 5), (data, 10)], "g t1.bin"),
        (&[(data, 1), (data, 10), (data, 10)], "g t2.bin"),
        // No data track: the first track.
        (&[(audio, 5), (audio, 900)], "g t1.raw"),
    ] {
        let f = gdi("g", tracks);
        let r = f.recognise();
        assert!(r.problems.is_empty(), "{tracks:?}");
        let set = &r.sets[0];
        assert_eq!(set.kind, SetKind::Gdi);
        // The members keep the descriptor's order.
        let names: Vec<String> = f
            .names(&set.members)
            .iter()
            .map(|n| n.to_string())
            .collect();
        assert_eq!(names.len(), tracks.len() + 1);
        assert_eq!(names[0], "g.gdi");
        assert!(names[1].starts_with("g t1."));
        assert_eq!(f.name(set.primary), primary, "{tracks:?}");
    }
}

#[test]
fn an_m3u_of_gdis_has_its_first_discs_largest_data_track_as_primary() {
    let mut f = gdi("d1", &[(true, 10), (false, 5), (true, 100)]);
    f.0.extend(gdi("d2", &[(true, 10), (false, 5), (true, 900)]).0);
    let f = f.text("Game.m3u", "d1.gdi\nd2.gdi\n");
    let r = f.recognise();
    assert!(r.problems.is_empty());
    assert_eq!(r.sets.len(), 1);
    assert_eq!(f.name(r.sets[0].primary), "d1 t3.bin");
}

/// ADR-048 A29 point 1: a cue's primary is its largest data track, the first of two as large, its
/// first track when it has no data track. One rule with a gdi's.
#[test]
fn a_cues_primary_is_its_largest_data_track() {
    const D: &str = "MODE1/2352";
    for (tracks, primary) in [
        (&[(D, 10), (D, 900)][..], "t2.bin"),
        (&[(D, 900), (D, 10)], "t1.bin"),
        (&[(D, 10), ("AUDIO", 5000), (D, 700), (D, 700)], "t3.bin"),
        (&[("AUDIO", 5000), (D, 10)], "t2.bin"),
        (&[("AUDIO", 10), ("AUDIO", 5000)], "t1.bin"),
    ] {
        let names: Vec<String> = (1..=tracks.len()).map(|n| format!("t{n}.bin")).collect();
        let refs: Vec<(&str, &str)> = names
            .iter()
            .map(|n| &**n)
            .zip(tracks.iter().map(|t| t.0))
            .collect();
        let mut f = Folder::new().text("g.cue", &cue(&refs));
        for (name, (_, size)) in names.iter().zip(tracks) {
            f = f.sized(name, *size);
        }
        let r = f.recognise();
        assert!(r.problems.is_empty());
        assert_eq!(f.name(r.sets[0].primary), primary, "{tracks:?}");
    }
}

/// The boot track of the one set of `f`: its name and its byte.
fn boot(f: &Folder) -> (&str, u64) {
    let r = f.recognise();
    assert!(r.problems.is_empty(), "{:?}", r.problems);
    assert_eq!(r.sets.len(), 1);
    (f.name(r.sets[0].boot.item), r.sets[0].boot.at)
}

/// The boot track of a cue of `text`, which names a.bin, b.bin and c.bin or the first of them.
fn boot_of(text: &str) -> (String, u64) {
    let mut f = Folder::new().text("g.cue", text);
    for name in ["a.bin", "b.bin", "c.bin"] {
        if text.contains(name) {
            f = f.file(name);
        }
    }
    let (name, at) = boot(&f);
    (name.to_owned(), at)
}

/// A29 point 2: a set signs in its first data track, not in its largest, at the track's INDEX 01.
#[test]
fn a_cues_boot_track_is_its_first_data_track_at_index_01() {
    // The audio track first, the data track behind a pregap of two seconds its file holds.
    let text = "FILE \"a.bin\" BINARY\n  TRACK 01 AUDIO\n    INDEX 01 00:00:00\n\
                FILE \"b.bin\" BINARY\n  TRACK 02 MODE1/2352\n    INDEX 00 00:00:00\n    INDEX 01 00:02:00\n\
                FILE \"c.bin\" BINARY\n  TRACK 03 MODE1/2352\n    INDEX 01 00:00:00\n";
    assert_eq!(boot_of(text), ("b.bin".into(), 150 * 2352));
    let f = Folder::new()
        .text("g.cue", text)
        .sized("a.bin", 5)
        .sized("b.bin", 10)
        .sized("c.bin", 900);
    assert_eq!(boot(&f), ("b.bin", 150 * 2352));
    assert_eq!(f.name(f.recognise().sets[0].primary), "c.bin");
    // The sector size is the mode's; a PREGAP the file does not hold moves nothing.
    let cooked = text.replace("MODE1/2352", "mode1/2048");
    assert_eq!(boot_of(&cooked), ("b.bin".into(), 150 * 2048));
    let single = "FILE \"a.bin\" BINARY\n  TRACK 01 MODE2/2352\n    PREGAP 00:02:00\n    INDEX 01 00:00:00\n";
    assert_eq!(boot_of(single), ("a.bin".into(), 0));
}

/// One file of every track: the tracks before the data track count in their own sector sizes.
#[test]
fn a_boot_track_inside_one_file_is_counted_past_the_tracks_before_it() {
    let text = "FILE \"a.bin\" BINARY\n  TRACK 01 AUDIO\n    INDEX 01 00:00:00\n  \
                TRACK 02 CDG\n    INDEX 01 00:00:10\n  \
                TRACK 03 MODE1/2048\n    INDEX 00 00:01:10\n    INDEX 01 00:03:10\n";
    let at = 10 * 2352 + 75 * 2448 + 150 * 2048;
    assert_eq!(boot_of(text), ("a.bin".into(), at));
}

/// A29 point 2: after a `REM HIGH-DENSITY AREA` line the first data track of that area boots.
#[test]
fn a_gd_rom_cue_boots_from_its_high_density_area() {
    let text = "REM SINGLE-DENSITY AREA\nFILE \"a.bin\" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n\
                REM HIGH-DENSITY AREA\nFILE \"b.bin\" BINARY\n  TRACK 02 AUDIO\n    INDEX 01 00:00:00\n\
                FILE \"c.bin\" BINARY\n  TRACK 03 MODE1/2352\n    INDEX 00 00:00:00\n    INDEX 01 00:03:00\n";
    assert_eq!(boot_of(text), ("c.bin".into(), 225 * 2352));
    assert_eq!(
        boot_of(&text.replace("HIGH-DENSITY AREA", "high-density area")).0,
        "c.bin"
    );
    // Another remark is none, and an area without a data track boots from the one before it.
    assert_eq!(boot_of(&text.replace("HIGH-DENSITY", "OTHER")).0, "a.bin");
    let audio = text.replace("TRACK 03 MODE1/2352", "TRACK 03 AUDIO");
    assert_eq!(boot_of(&audio), ("a.bin".into(), 0));
}

/// The layout of a tool that appends each gap to the file before: a track's `TRACK` and `INDEX 00`
/// are under that file and its `INDEX 01` under the next, which is the file the track is in.
#[test]
fn a_track_is_in_the_file_its_index_01_is_in() {
    // Audio first; the data track's gap is at the end of the audio file.
    let text = "FILE \"a.bin\" BINARY\n  TRACK 01 AUDIO\n    INDEX 01 00:00:00\n  \
                TRACK 02 MODE1/2352\n    INDEX 00 05:00:00\n\
                FILE \"b.bin\" BINARY\n    INDEX 01 00:00:00\n  \
                TRACK 03 AUDIO\n    INDEX 00 10:00:00\n\
                FILE \"c.bin\" BINARY\n    INDEX 01 00:00:00\n";
    assert_eq!(boot_of(text), ("b.bin".into(), 0));
    let sized = |text: &str| {
        let f = Folder::new()
            .text("g.cue", text)
            .sized("a.bin", 900)
            .sized("b.bin", 10)
            .sized("c.bin", 800);
        f.name(f.recognise().sets[0].primary).to_owned()
    };
    assert_eq!(
        sized(text),
        "b.bin",
        "the one data track, not the largest file"
    );
    // The next track in the new file is counted from the one placed there.
    let next = text.replace(
        "TRACK 03 AUDIO\n    INDEX 00 10:00:00",
        "TRACK 03 MODE1/2048\n    INDEX 01 00:00:10",
    );
    let next = next.replace("TRACK 02 MODE1/2352", "TRACK 02 AUDIO");
    assert_eq!(boot_of(&next), ("b.bin".into(), 10 * 2352));
    // A GD-ROM's area is the one its INDEX 01 is in.
    let gd = "FILE \"a.bin\" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 01 00:00:00\n  \
              TRACK 02 MODE1/2352\n    INDEX 00 05:00:00\nREM HIGH-DENSITY AREA\n\
              FILE \"b.bin\" BINARY\n    INDEX 01 00:00:00\n";
    assert_eq!(boot_of(gd), ("b.bin".into(), 0));
}

/// A file of several tracks is what its first track is.
#[test]
fn a_file_of_several_tracks_is_data_when_its_first_track_is() {
    for (first, second, primary) in [
        ("MODE1/2352", "AUDIO", "a.bin"),
        ("AUDIO", "MODE1/2352", "b.bin"),
    ] {
        let text = format!(
            "FILE \"a.bin\" BINARY\n  TRACK 01 {first}\n    INDEX 01 00:00:00\n  \
             TRACK 02 {second}\n    INDEX 01 00:02:00\n\
             FILE \"b.bin\" BINARY\n  TRACK 03 MODE1/2352\n    INDEX 01 00:00:00\n"
        );
        let f = Folder::new()
            .text("g.cue", &text)
            .sized("a.bin", 900)
            .sized("b.bin", 10);
        assert_eq!(f.name(f.recognise().sets[0].primary), primary, "{first}");
    }
}

/// Hostile orders of the same lines: every one is a set with a boot track in one of its files.
#[test]
fn an_index_01_under_another_file_never_fails_the_set() {
    let cue = |lines: &[&str]| lines.join("\n") + "\n";
    const A: &str = "FILE \"a.bin\" BINARY";
    const B: &str = "FILE \"b.bin\" BINARY";
    const C: &str = "FILE \"c.bin\" BINARY";
    const DATA: &str = "TRACK 01 MODE1/2048";
    const AUDIO: &str = "TRACK 02 AUDIO";
    let gap = "INDEX 00 00:01:00";
    let at = "INDEX 01 00:02:00";
    for (lines, file, byte) in [
        // An index before any track, or with no file.
        (&[at, A, at, DATA, at][..], "a.bin", 150 * 2048),
        // The gap under the new file too: the first byte of the new file counts, not the gap's.
        (&[A, DATA, B, gap, at], "b.bin", 150 * 2048),
        // Only a gap under the new file: the track stays where its TRACK is.
        (&[A, DATA, B, gap], "a.bin", 0),
        (&[A, DATA, gap, B, "INDEX 02 00:09:00"], "a.bin", 75 * 2048),
        // Files without a track between the two lines.
        (&[A, DATA, gap, B, C, at], "c.bin", 150 * 2048),
        // The first INDEX 01 counts, in the same file and in a later one.
        (&[A, DATA, at, "INDEX 01 00:00:00"], "a.bin", 150 * 2048),
        (&[A, DATA, at, B, "INDEX 01 00:00:00"], "a.bin", 150 * 2048),
        // The gap's time is a file's own: a huge one moves nothing in the next file.
        (
            &[A, DATA, "INDEX 00 4294967295:0:0", B, at, AUDIO, gap],
            "b.bin",
            150 * 2048,
        ),
    ] {
        assert_eq!(boot_of(&cue(lines)), (file.into(), byte), "{lines:?}");
    }
}

/// A cue is the drive's: numbers that make no sense give an offset nothing signs at, no problem.
#[test]
fn an_index_that_makes_no_sense_never_fails_the_set() {
    let track = |index: &str| format!("FILE \"a.bin\" BINARY\n  TRACK 01 MODE1/2352\n{index}");
    for (index, at) in [
        ("", 0),
        ("INDEX 01\n", 0),
        ("INDEX 01 x:y:z\n", 0),
        ("INDEX 01 00:02\n", 0),
        ("INDEX 01 00:02:00:00\n", 0),
        ("INDEX 01 -1:00:00\n", 0),
        ("INDEX 00 00:05:00\nINDEX 01 00:02:00\n", 375 * 2352),
        ("INDEX 00 00:02:00\n", 150 * 2352),
    ] {
        assert_eq!(boot_of(&track(index)), ("a.bin".into(), at), "{index}");
    }
    let huge = track("INDEX 01 4294967295:4294967295:4294967295\n").replace("2352", "4294967295");
    assert_eq!(boot_of(&huge), ("a.bin".into(), u64::MAX));
}

/// A set of discs boots from its first, whatever that is; a gdi and a set without a data track from
/// their primary's first byte (never read for a gdi: A26 point 1).
#[test]
fn an_m3u_boots_from_its_first_disc_and_a_gdi_from_its_primary() {
    let track = |bin: &str| {
        format!("FILE \"{bin}\" BINARY\n  TRACK 01 MODE1/2352\n    INDEX 00 00:00:00\n    INDEX 01 00:02:00\n")
    };
    let f = Folder::new()
        .text("g.m3u", "d1.cue\nd2.cue\n")
        .text("d1.cue", &track("d1.bin"))
        .text("d2.cue", &track("d2.bin"))
        .file("d1.bin")
        .sized("d2.bin", 900);
    assert_eq!(boot(&f), ("d1.bin", 150 * 2352));
    let f = Folder::new()
        .text("g.m3u", "d1.chd\nd2.chd\n")
        .file("d1.chd")
        .file("d2.chd");
    assert_eq!(boot(&f), ("d1.chd", 0));
    assert_eq!(
        boot(&gdi("g", &[(true, 10), (false, 5), (true, 100)])),
        ("g t3.bin", 0)
    );
    assert_eq!(
        boot_of(&cue(&[("a.bin", "AUDIO"), ("b.bin", "AUDIO")])),
        ("a.bin".into(), 0)
    );
}

#[test]
fn a_gdi_whose_count_does_not_match_is_set_bad() {
    let f = Folder::new()
        .text("g.gdi", "2\n1 0 4 2352 track01.bin 0\n")
        .file("track01.bin");
    assert_eq!(f.recognise().problems, [(0, Problem::SetBad)]);
}

#[test]
fn an_m3u_of_two_discs_is_one_set_with_every_discs_tracks() {
    let f = Folder::new()
        .text(
            "Game.m3u",
            "#EXTM3U\nGame (Disc 1).cue\n\nGame (Disc 2).cue\n",
        )
        .text(
            "Game (Disc 1).cue",
            &cue(&[("Game (Disc 1).bin", "MODE2/2352")]),
        )
        .text(
            "Game (Disc 2).cue",
            &cue(&[("Game (Disc 2).bin", "MODE2/2352")]),
        )
        .file("Game (Disc 1).bin")
        .file("Game (Disc 2).bin");
    let r = f.recognise();
    assert!(r.problems.is_empty());
    assert_eq!(r.sets.len(), 1, "the discs' cues are not sets of their own");
    let set = &r.sets[0];
    assert_eq!(set.kind, SetKind::M3u);
    assert_eq!(
        f.names(&set.members),
        [
            "Game.m3u",
            "Game (Disc 1).cue",
            "Game (Disc 1).bin",
            "Game (Disc 2).cue",
            "Game (Disc 2).bin"
        ]
    );
    assert_eq!(
        f.name(set.primary),
        "Game (Disc 1).bin",
        "the first disc's primary"
    );
    assert!(r.loose.is_empty());
}

#[test]
fn an_m3u_of_plain_images_has_the_first_image_as_primary() {
    let f = Folder::new()
        .text("g.m3u", "g1.chd\ng2.chd\n")
        .file("g2.chd")
        .file("g1.chd");
    let r = f.recognise();
    assert_eq!(f.names(&r.sets[0].members), ["g.m3u", "g1.chd", "g2.chd"]);
    assert_eq!(f.name(r.sets[0].primary), "g1.chd");
}

#[test]
fn an_m3u_counts_its_discs_and_a_cue_or_gdi_is_one() {
    // An m3u of two cue discs: 2.
    let f = Folder::new()
        .text("g.m3u", "d1.cue\nd2.cue\n")
        .text("d1.cue", &cue(&[("d1.bin", "MODE2/2352")]))
        .text("d2.cue", &cue(&[("d2.bin", "MODE2/2352")]))
        .file("d1.bin")
        .file("d2.bin");
    let r = f.recognise();
    assert!(r.problems.is_empty());
    assert_eq!(r.sets[0].discs, 2);
    // A cue with two bins: 1.
    let f = Folder::new()
        .text(
            "a.cue",
            &cue(&[("a1.bin", "MODE1/2352"), ("a2.bin", "AUDIO")]),
        )
        .file("a1.bin")
        .file("a2.bin");
    assert_eq!(f.recognise().sets[0].discs, 1);
    // A gdi of three tracks: 1.
    let f = Folder::new()
        .text(
            "g.gdi",
            "3\n1 0 4 2352 t1.bin 0\n2 756 0 2352 t2.raw 0\n3 45000 4 2352 t3.bin 0\n",
        )
        .file("t1.bin")
        .file("t2.raw")
        .file("t3.bin");
    assert_eq!(f.recognise().sets[0].discs, 1);
    // An m3u of plain images: one disc each.
    let f = Folder::new()
        .text("p.m3u", "p1.chd\np2.chd\np3.chd\n")
        .file("p1.chd")
        .file("p2.chd")
        .file("p3.chd");
    assert_eq!(f.recognise().sets[0].discs, 3);
    assert_eq!(LOOSE_DISCS, 1);
}

#[test]
fn a_mixed_m3u_of_a_cue_disc_and_a_plain_image_is_two_discs() {
    // From names alone d1.bin and d2.chd look alike (RUY-1590: Library1 counted 1); the m3u
    // resolves d1.cue with its track and d2.chd as two discs.
    let f = Folder::new()
        .text("Mixed.m3u", "d1.cue\nd2.chd\n")
        .text("d1.cue", &cue(&[("d1.bin", "MODE2/2352")]))
        .file("d1.bin")
        .file("d2.chd");
    let r = f.recognise();
    assert!(r.problems.is_empty());
    let set = &r.sets[0];
    assert_eq!(
        f.names(&set.members),
        ["Mixed.m3u", "d1.cue", "d1.bin", "d2.chd"]
    );
    assert_eq!(set.discs, 2);
    assert_eq!(
        ruya_ids::check_disc_count(f.name(set.members[0]), set.members.len(), set.discs),
        Ok(())
    );
}

#[test]
fn an_m3u_with_a_nested_or_missing_disc_has_no_count() {
    // A disc that is not accepted refuses the whole m3u, so no set (and no count) is made: only
    // accepted discs are ever counted.
    for (playlist, problem) in [
        ("d1.chd\nother.m3u\n", Problem::SetNested),
        ("d1.chd\nd2.chd\n", Problem::MemberMissing),
        ("d1.chd\nd1.chd\n", Problem::MemberDuplicate),
    ] {
        let f = Folder::new()
            .text("g.m3u", playlist)
            .text("other.m3u", "x.chd\n")
            .file("d1.chd")
            .file("x.chd");
        let r = f.recognise();
        assert!(
            r.sets.iter().all(|s| f.name(s.members[0]) != "g.m3u"),
            "{playlist:?}"
        );
        assert_eq!(r.problems[0], (0, problem), "{playlist:?}");
    }
}

#[test]
fn names_match_with_case_ignored_but_an_exact_name_wins() {
    let f = Folder::new()
        .text("g.cue", &cue(&[("GAME.BIN", "MODE1/2352")]))
        .file("game.bin");
    let r = f.recognise();
    assert_eq!(f.names(&r.sets[0].members), ["g.cue", "game.bin"]);
    let f = Folder::new()
        .text("g.cue", &cue(&[("Game.bin", "MODE1/2352")]))
        .file("game.bin")
        .file("Game.bin");
    let r = f.recognise();
    assert_eq!(f.names(&r.sets[0].members), ["g.cue", "Game.bin"]);
    assert_eq!(f.names(&r.loose), ["game.bin"]);
    let f = Folder::new()
        .text("g.cue", &cue(&[("GAME.bin", "MODE1/2352")]))
        .file("game.bin")
        .file("Game.bin");
    assert_eq!(f.recognise().problems, [(0, Problem::MemberAmbiguous)]);
}

#[test]
fn a_missing_member_refuses_the_set_and_claims_what_it_named() {
    let f = Folder::new()
        .text(
            "g.cue",
            &cue(&[("t1.bin", "MODE1/2352"), ("t2.bin", "AUDIO")]),
        )
        .file("t1.bin");
    let r = f.recognise();
    assert!(r.sets.is_empty());
    assert_eq!(r.problems, [(0, Problem::MemberMissing)]);
    assert!(
        r.loose.is_empty(),
        "t1.bin is the refused set's, not a loose file"
    );
}

#[test]
fn a_member_that_is_not_a_plain_sibling_name_is_refused() {
    for name in [
        "../other/t.bin",
        "sub/t.bin",
        "sub\\t.bin",
        "C:t.bin",
        "C:\\t.bin",
        "/t.bin",
        ".hidden.bin",
        "..",
    ] {
        let f = Folder::new()
            .text("g.cue", &cue(&[(name, "MODE1/2352")]))
            .file("t.bin");
        let r = f.recognise();
        assert_eq!(r.problems, [(0, Problem::MemberNotSibling)], "{name}");
        assert_eq!(
            f.names(&r.loose),
            ["t.bin"],
            "{name}: nothing of it resolved"
        );
    }
}

/// A refused set tells the names with its problem, the first met, and not those with another.
#[test]
fn a_refused_set_tells_the_names_at_fault() {
    let audio = |name| (name, "AUDIO");
    let f = Folder::new()
        .text(
            "g.cue",
            &cue(&["gone", "sub/t.bin", "t.bin", "lost"].map(audio)),
        )
        .file("t.bin");
    let r = f.recognise();
    assert_eq!(r.problems, [(0, Problem::MemberMissing)]);
    assert_eq!(
        r.at_fault,
        [(0, vec!["gone".to_owned(), "lost".to_owned()])]
    );
    // A set refused for no name of its own has none.
    let f = Folder::new().text("g.cue", &cue(&[]));
    assert!(f.recognise().at_fault.is_empty());
}

#[test]
fn a_member_that_is_a_link_or_a_folder_is_refused() {
    let f = Folder::new()
        .text("g.cue", &cue(&[("t.bin", "MODE1/2352")]))
        .kind("t.bin", ItemKind::Link);
    assert_eq!(f.recognise().problems, [(0, Problem::MemberLink)]);
    let f = Folder::new()
        .text("g.m3u", "disc1\n")
        .kind("disc1", ItemKind::Other);
    assert_eq!(f.recognise().problems, [(0, Problem::MemberNotFile)]);
}

#[test]
fn an_m3u_that_names_itself_or_another_m3u_is_nested() {
    let f = Folder::new().text("g.m3u", "g.m3u\n");
    assert_eq!(f.recognise().problems, [(0, Problem::SetNested)]);
    let f = Folder::new()
        .text("a.m3u", "b.m3u\n")
        .text("b.m3u", "x.chd\n")
        .file("x.chd");
    let r = f.recognise();
    assert_eq!(r.problems, [(0, Problem::SetNested)]);
    assert!(r.sets.is_empty(), "b.m3u was claimed by the refused a.m3u");
    assert_eq!(f.names(&r.loose), ["x.chd"]);
}

#[test]
fn a_member_named_twice_is_a_duplicate() {
    let f = Folder::new()
        .text(
            "g.cue",
            &cue(&[("t.bin", "MODE1/2352"), ("t.bin", "AUDIO")]),
        )
        .file("t.bin");
    assert_eq!(f.recognise().problems, [(0, Problem::MemberDuplicate)]);
    let f = Folder::new()
        .text("g.m3u", "d1.chd\nD1.CHD\n")
        .file("d1.chd");
    assert_eq!(f.recognise().problems, [(0, Problem::MemberDuplicate)]);
}

#[test]
fn a_member_of_another_set_is_shared() {
    let f = Folder::new()
        .text("a.cue", &cue(&[("t.bin", "MODE1/2352")]))
        .text("b.cue", &cue(&[("t.bin", "MODE1/2352")]))
        .file("t.bin");
    let r = f.recognise();
    assert_eq!(r.sets.len(), 1);
    assert_eq!(f.names(&r.sets[0].members), ["a.cue", "t.bin"]);
    assert_eq!(r.problems, [(1, Problem::MemberShared)]);
}

#[test]
fn a_descriptor_that_is_not_read_or_not_its_format_is_set_bad() {
    let f = Folder::new().file("big.cue");
    assert_eq!(
        f.recognise().problems,
        [(0, Problem::SetBad)],
        "too big to read: no text"
    );
    let f = Folder::new().text("q.cue", "FILE \"open quote BINARY\n");
    assert_eq!(f.recognise().problems, [(0, Problem::SetBad)]);
    let f = Folder::new().text("t.cue", "TRACK 01 AUDIO\n");
    assert_eq!(
        f.recognise().problems,
        [(0, Problem::SetBad)],
        "a track before any file"
    );
    let mut f = Folder::new();
    f.0.push((
        "l.cue".into(),
        ItemKind::File,
        3,
        Some(vec![0xff, 0xfe, b'F']),
    ));
    assert_eq!(f.recognise().problems, [(0, Problem::SetBad)], "not UTF-8");
}

#[test]
fn a_descriptor_that_names_nothing_is_empty() {
    let f = Folder::new().text("e.m3u", "# nothing\n\n");
    assert_eq!(f.recognise().problems, [(0, Problem::SetEmpty)]);
    let f = Folder::new().text("e.cue", "REM only\n");
    assert_eq!(f.recognise().problems, [(0, Problem::SetEmpty)]);
}

#[test]
fn a_byte_order_mark_and_crlf_lines_are_read() {
    let f = Folder::new()
        .text(
            "g.cue",
            "\u{feff}FILE \"t.bin\" BINARY\r\n  TRACK 01 MODE1/2352\r\n",
        )
        .file("t.bin");
    let r = f.recognise();
    assert!(r.problems.is_empty());
    assert_eq!(f.names(&r.sets[0].members), ["g.cue", "t.bin"]);
}

#[test]
fn a_link_named_like_a_descriptor_is_no_set() {
    let f = Folder::new().kind("g.cue", ItemKind::Link).file("t.bin");
    let r = f.recognise();
    assert!(r.sets.is_empty());
    assert!(r.problems.is_empty());
    assert_eq!(f.names(&r.loose), ["t.bin"]);
}
