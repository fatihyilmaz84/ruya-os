# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; a Sonnet lead escalates hard-to-undo decisions to an Opus agent ("Model tiers"); complex and hard tickets get an Opus pre-build and code review**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). This file is the lead's session record.

## State after lead-62 (Sonnet, 2026-12-01; owner: "quick wins, simple tickets")

- **Merged (2):** RUY-1287 (the whole-list `# modes:` pin is gone; the comparison now lives in `Get-VmModesProblems` in `vm-queue-lib.ps1`, which `lint-vm-checks.ps1` 1c uses for every `vm-*.sh`, with four fixtures; the builder rightly did not add a second parser in bash), RUY-1429 (one `ruya_ids::MAX_PAGE`; `tst_controllers` waits on conditions: 20/20 alone, 5/5 under load, original red never reproduced). Reviewed by me from the diff (no Opus: values unchanged, no contract change). Gate: 2638 QML passed, 0 failed. Range lead-62: bb80744f..HEAD. D: 107 GB free; no worktree left.
- **Filed:** RUY-1447 (`tst_game_screenshots::test_a_picture_that_cannot_be_loaded_says_so` load flake, line 269), RUY-1448 (`dev.ps1 qml -Repeat N` and a summary line). Both inbox, both simple, Ready after a "Lead review before the build" comment.
- **Weekly plan was 78 % (resets 2026-12-04 18:00 UTC):** one or two lanes, simple tickets only, until then. RUY-1445 (sevenz-rust2) still waits for the reset.
- **Next quick wins:** 1447, 1448, 1432 (rust-version 1.85), 1433, 1425 (Dell bench), 1382; Backlog `complexity:simple` + `owner:builder` has about 100 more (e.g. 965, 961, 684, 758, 663); each needs a Ready move and a pre-build review comment. Tickets with literal `\n` in the description lack acceptance criteria and cannot be made Ready (1429 had it): fix with `update description`.

## State after lead-61 (Sonnet, 2026-12-01; short session, owner: "only simple ROM Manager tasks")

- **Merged (3):** RUY-1428 (tst_apps icon wait; cause never reproduced, so if `tst_apps` flakes again, reopen), RUY-1435 (`catalog::clip` now uses `ruya_ids::plain_char`, strips bidi; `title_of` clips every branch), RUY-1436 (docs: x-ruya-systems rules and emulator fragment). Gate: 2638 QML passed, 0 failed. Filed inbox RUY-1439 (samples/hello-emulator), RUY-1440 (real-lister 256 KiB cap test). Range lead-61: 350f257e..HEAD. D: 93 GB free after `cargo clean`.
- **No simple ROM Manager ticket is buildable:** RM-0..RM-4 (1408-1412) wait on the spikes (109, 1391, 1385), DS-1 (1403) and Kit-1. Small ones left: 1429 (MAX_PAGE), 1425 (Dell bench), 1432, 1382 (the clip part of it is done now), 1433.
- **RUY-1423 merged later the same session (owner: "review 1423 first"):** Opus review APPROVE, no blocking findings; gate ALL GREEN (2638 QML). Its own branch run had two reds that were not its code: `cargo deny` RUSTSEC-2026-0624 on sevenz-rust2 (main was red on it too: dated ignore in `services/deny.toml`, upgrade = RUY-1445, builder, complex) and a `ruya-session` timing assert (RUY-1446, load flake). Follow-ups: RUY-1441 (IPAddressDeny ranges; never deny 64:ff9b::/96), 1442 (F-1c: 40 games = 40 handshakes, design first), 1443, 1444. The branch needed a merge of main first (one conflict in PATTERNS.md, resolved). VM queue (RUY-390 comment): `vm-romfetch-check.sh unit`, `fetch`; the first image build also proves ring compiles in the image.
- **Owner, 2026-12-01: RUY-1445 (sevenz-rust2 upgrade, drops the deny.toml ignore) runs AFTER the weekly reset (2026-12-04 18:00 UTC)**, with an Opus builder and an Opus review; its pre-build review must check `header7z.rs` against the new library.
- **Image 0.0.113 BUILT and on the Dell (owner asked, 2026-12-01):** from 214a479d, CHAIN OK (build 148 min, disk 68, oci 27; the slim fix worked, ring compiled). Dell booted 0.0.113 / rollback 0.0.112, shell running; only `bootloader-update.service` fails (also before). `vm-romfetch-check.sh check` passed ON THE DELL incl. live fetches (exposure 1.5 < the 2.2 estimate). **VM queue DONE (owner: "run it"): ALL GREEN, 33 checks + conformance 25/25** (see the RUY-390 comment). The first run's 2 reds were a wrong check (systemd 259 shows `RestrictAddressFamilies=none` as an empty value), fixed in 6080b22a. `vm-queue.ps1` refuses to start while ANY qemu runs, also an Android emulator: ask before stopping one. **Still to do:** the update/rollback drill (not needed unless updates/greenboot change); look into `bootloader-update.service` (is there a ticket?); a `free-space.ps1` compaction (`wsl --manage --compact`) takes over an hour and blocks WSL meanwhile.
- **The unlocked ROM Manager chain now:** ID-1 = RUY-1418 (after 1423, now free) still needs the spike results; 1421, 1382 also touch this area.

## State after lead-60 (Sonnet, 2026-11-30/12-01; the owner was present; owner priority: the ROM Manager)

- **Review range:** b3fdb6b2..350f257e. **Paper Plane `changes` cursor:** 12204. GitHub CI of the pushes was not looked at: `gh run list -L 3`.
- **Merged today (10):** 1397 (zip read-once, shared `Pinned`), 1389 (unit-file test helpers), 1393 (VM lint runs 4 sections at a time, hang guard: about 2.7x faster), 1417 (ruya-romfetch pure core), 1366 (GameData1 read-side manage methods), 1398 (s+L signature test), 1394 (oversized-argument conformance case), 1399 (FixMatch, Delete, 500-id cap), 1413 (Library1 Play-with store). Also a `sha2` 0.11.3 lock fix (yanked 0.11.2 had made `cargo deny` red on main) and the previous lead's `50-slim.sh` fix (01cec5cb).

## Do first
1. After any Rust gate run `cargo clean --manifest-path services\Cargo.toml --profile dev` (D: is 107 GB free now).
2. Weekly plan: see lead-62 above.
3. **ROM Manager path (formation RUY-1149; the architect's report is ADR-015 A1, ADR-048 A13, A14, A14.6 in 00-overview).** Spikes first, on the Dell (no image needed): RUY-109 (Qt runtime and extension; the owner chose Fedora's KDE6 Flatpak runtime if F44 has one, else Flathub), RUY-1391 (image-owned Flatpak installation), RUY-1385 (gamedata reading the shell's mounts). Design: DS-1 = RUY-1403 (lead; the canvas still draws BIOS, no multi-disc; art line decided by the owner). Then, in order: PW-2 = RUY-1414 (needs an Opus pre-build review and the `origin=only` decision: ask the player once per system), RUY-1384, Kit-1 = RUY-1404 (runs ALONE in `shell/qml`, after 109), Kit-2/Kit-4, RM-0 = RUY-1408, ID-1 = RUY-1418 (after 1423), RM-1..RM-4, D-1 = RUY-1368.
4. Inbox tickets from lead-60/61 to plan (all small): 1425 (Dell bench), 1426, 1427, 1430, 1431, 1432 (rust-version 1.85), 1433, 1437 (lead design), 1438; PW-1b = 1424 (recomps, later).

## Concerns (ranked)
1. 0.0.113 carries the first real run of the mover, the helper sandbox, the app.slice cap, gamedata manage and Library1 Play-with; the Linux-only paths are host-unverified.
2. Load-sensitive QML tests flake under lanes (`tst_apps` red once in a gate, green alone: RUY-1428; `tst_whos_playing`, `tst_controllers`: RUY-1429).
3. `docs/PAPERPLANE-PILOT.md` still describes repo-level usage hooks; `.claude/settings.local.json` holds only `env`. The Paper Plane plugin was updated to 0.36.0 at the end of the session (the server asked for it); restart sessions; check `GET /api/usage/health?project=RUY` for `duplicate_hooks` (was true at 18:21Z; telemetry in `~/.claude/settings.json` is the other source, rows are keyed by request id).
4. The VRR and present-timing spike RUY-1434 (low): the chain Wine Wayland, `commit-timing-v1` in the compositor, VRR in Display1 does not exist today.
5. Instruction budgets still over (root CLAUDE.md 10.9 KB, shell/CLAUDE.md 7.6 KB); the next architect audit around lead-64.

## Process in lead-60
- **Worked:** an Opus pre-build review per complex ticket (1366 and 1413 were each split or rewritten; 1417 split into F-1a/F-1b); an architect pass for the whole ROM Manager path and one for the HTTPS stack; Opus code reviews caught real gaps (a crash-safety orphan in 1399, an untested guest rule in 1413, a missing hang guard in 1393); word-level merge of the long spec rows in 03 (split on spaces with a newline marker, `git merge-file`, rejoin) worked three times.
- **Mistakes:** I wrote one wrong acceptance criterion (1398: `verify_strict` vs `verify`; the builder proved it from the dalek source); tickets created with literal `\n` in a plain string parameter lost their sections (use the JSON `batch` form); the first handoff note said the image was still building when it had failed; four lanes plus a gate nearly filled D:.
- Process: RUY-1393 (parallel VM lint, hang guard); RUY-1428/1429 (flake fixes); `LEAD.md` unchanged.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-01 (lead-62) | bb80744f..HEAD | 2 merged (1287, 1429) | 0 blocking; 2 inbox filed (1447, 1448) | 2638 QML, 0 failed (1 gate) | none run |
| 2026-12-01 (lead-61) | 350f257e..HEAD | 4 merged (1428, 1435, 1436, 1423) | 0 blocking; my pre-build review widened 1435 (bidi in `clip`); 8 inbox filed (1439-1446) | 2638 QML, 0 failed (2 gates) | image 0.0.113 built; Dell updated; romfetch check passed on the Dell; VM queue not run |
| 2026-12-01 (lead-60) | 53eb114a..HEAD | 9 merged (1397, 1389, 1393, 1417, 1366, 1398, 1394, 1399, 1413); 1423, 1428 open | round 2 on 1393, 1366, 1399, 1413; 17 inbox filed; 25 ROM Manager tickets planned; ADRs 015 A1, 048 A13, A14, A14.6 | 2629 QML, 0 failed (3 gates, one red then green: tst_apps flake) | image 0.0.113 failed in slim, not rebuilt |
| 2026-11-30 (lead-59) | a420a975..HEAD | 10 merged | round 2 on 1309, 1310, 1387; 8 inbox filed; A12.2 | 2629 QML | 0.0.113 build started |
