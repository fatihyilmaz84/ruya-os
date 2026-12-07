use super::*;

/// A folder: (name, kind, descriptor text).
struct Folder(Vec<(String, ItemKind, Option<Vec<u8>>)>);

impl Folder {
    fn new() -> Folder {
        Folder(Vec::new())
    }

    fn file(mut self, name: &str) -> Folder {
        self.0.push((name.to_owned(), ItemKind::File, None));
        self
    }

    fn text(mut self, name: &str, text: &str) -> Folder {
        self.0.push((
            name.to_owned(),
            ItemKind::File,
            Some(text.as_bytes().to_vec()),
        ));
        self
    }

    fn kind(mut self, name: &str, kind: ItemKind) -> Folder {
        self.0.push((name.to_owned(), kind, None));
        self
    }

    fn items(&self) -> Vec<Item<'_>> {
        self.0
            .iter()
            .map(|(name, kind, text)| Item {
                name,
                kind: *kind,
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

#[test]
fn a_gdi_is_one_set_whose_primary_is_its_first_data_track() {
    let gdi = "3\n1 0 4 2352 track01.bin 0\n2 756 0 2352 \"track 02.raw\" 0\n3 45000 4 2352 track03.bin 0\n";
    let f = Folder::new()
        .text("Game.gdi", gdi)
        .file("track01.bin")
        .file("track 02.raw")
        .file("track03.bin");
    let r = f.recognise();
    assert!(r.problems.is_empty());
    let set = &r.sets[0];
    assert_eq!(set.kind, SetKind::Gdi);
    assert_eq!(
        f.names(&set.members),
        ["Game.gdi", "track01.bin", "track 02.raw", "track03.bin"]
    );
    assert_eq!(f.name(set.primary), "track01.bin");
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
    f.0.push(("l.cue".into(), ItemKind::File, Some(vec![0xff, 0xfe, b'F'])));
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
