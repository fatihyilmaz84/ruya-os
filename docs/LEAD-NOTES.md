# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; a Sonnet lead escalates hard-to-undo decisions to an Opus agent ("Model tiers"); complex and hard tickets get an Opus pre-build and code review**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). This file is the lead's session record.

## State after lead-61 (Sonnet, 2026-12-01; short session, owner: "only simple ROM Manager tasks")

- **Merged (3):** RUY-1428 (tst_apps icon wait; cause never reproduced, so if `tst_apps` flakes again, reopen), RUY-1435 (`catalog::clip` now uses `ruya_ids::plain_char`, strips bidi; `title_of` clips every branch), RUY-1436 (docs: x-ruya-systems rules and emulator fragment). Gate: 2638 QML passed, 0 failed. Filed inbox RUY-1439 (samples/hello-emulator), RUY-1440 (real-lister 256 KiB cap test). Range lead-61: 350f257e..HEAD. D: 93 GB free after `cargo clean`.
- **No simple ROM Manager ticket is buildable:** RM-0..RM-4 (1408-1412) wait on the spikes (109, 1391, 1385), DS-1 (1403) and Kit-1. Small ones left: 1429 (MAX_PAGE), 1425 (Dell bench), 1432, 1382 (the clip part of it is done now), 1433.
- **RUY-1423 still In Review, PARTIAL (hard, security; needs the full test first, then an Opus review).** The owner asked for simple tasks only and weekly usage was 72 %, so I left it. Worktree `D:\dev\RuyaOS-worktrees\RUY-1423` kept.

## State after lead-60 (Sonnet, 2026-11-30/12-01; the owner was present; owner priority: the ROM Manager)

- **Review range:** b3fdb6b2..350f257e. **Paper Plane `changes` cursor:** 12204. GitHub CI of the pushes was not looked at: `gh run list -L 3`.
- **Merged today (10):** 1397 (zip read-once, shared `Pinned`), 1389 (unit-file test helpers), 1393 (VM lint runs 4 sections at a time, hang guard: about 2.7x faster), 1417 (ruya-romfetch pure core), 1366 (GameData1 read-side manage methods), 1398 (s+L signature test), 1394 (oversized-argument conformance case), 1399 (FixMatch, Delete, 500-id cap), 1413 (Library1 Play-with store). Also a `sha2` 0.11.3 lock fix (yanked 0.11.2 had made `cargo deny` red on main) and the previous lead's `50-slim.sh` fix (01cec5cb).
- **In flight at the handoff:** RUY-1423 (F-1b, ruya-romfetch HTTPS helper; t/RUY-1423-romfetch-https, fd12878f) is In Review but PARTIAL: its full `dev.ps1 test` was stopped, so run the test first; Opus review (security); read my comment on the ticket (an open question: the host's Linux clippy skips ruya-romfetch; three inbox lines to file). RUY-1428 (tst_apps icon-wait flake; t/RUY-1428-tst-apps-icon-wait, 0ccbd39d) is In Review but PARTIAL too: the cause was never reproduced, `tst_apps` alone passes, the full test was stopped (an earlier run was red only on the test member lint, fixed by a top-level helper `imageReady`; re-check that lint on the final file), the 20-run load loop was done on the pre-refactor file only. Run the full test first. Worktrees under `D:\dev\RuyaOS-worktrees`.
- **Image 0.0.113 never built.** The first attempt failed after 121 min in `50-slim.sh` (a SIGPIPE race of `printf | grep -q` under pipefail; fixed in 01cec5cb, unproven in a build). The owner decided: no image today.

## Do first
1. Review and merge 1423 and 1428; one `merge-gate.ps1`; `push-main.ps1`; look at CI. `cargo clean --manifest-path services\Cargo.toml --profile dev` in the main checkout after every gate (D: fell to 2.4 GB once; four lanes + the gate's target).
2. **Weekly plan usage was 70 % (resets 2026-12-04 18:00 UTC): one or two lanes, no spikes, until then, unless the owner says otherwise.** The owner said at the end: no new tasks today.
3. **Build image 0.0.113** (`wsl -d FedoraLinux-44 -- bash -lc 'cd /mnt/d/dev/RuyaOS && scripts/image-chain.sh 0.0.113 oci'`, about 3.5 h): merge nothing and run no test beside it. BEFORE it: delete `/var/lib/ruyaos/gamedata/index.json` on the VM and the Dell (the entry record gained a required `added`; no migrations). Then free-space, the VM queue (RUY-390's comment of lead-60 lists every check: `vm-roms-check.sh manage`, `vm-library-check.sh playwith` with its CreateGuest step, `scripts/conformance.sh`, the carried list) and `dell-update.sh`.
4. **ROM Manager path (formation RUY-1149; the architect's report is ADR-015 A1, ADR-048 A13, A14, A14.6 in 00-overview).** Spikes first, on the Dell (no image needed): RUY-109 (Qt runtime and extension; the owner chose Fedora's KDE6 Flatpak runtime if F44 has one, else Flathub), RUY-1391 (image-owned Flatpak installation), RUY-1385 (gamedata reading the shell's mounts). Design: DS-1 = RUY-1403 (lead; the canvas still draws BIOS, no multi-disc; art line decided by the owner). Then, in order: PW-2 = RUY-1414 (needs an Opus pre-build review and the `origin=only` decision: ask the player once per system), RUY-1384, Kit-1 = RUY-1404 (runs ALONE in `shell/qml`, after 109), Kit-2/Kit-4, RM-0 = RUY-1408, ID-1 = RUY-1418 (after 1423), RM-1..RM-4, D-1 = RUY-1368.
5. Inbox tickets from today to plan (all small): 1425 (Dell bench), 1426, 1427, 1429, 1430, 1431, 1432 (rust-version 1.85), 1433, 1435, 1436, 1437 (lead design), 1438; PW-1b = 1424 (recomps, later).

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
| 2026-12-01 (lead-61) | 350f257e..HEAD | 3 merged (1428, 1435, 1436); 1423 open | 0 blocking; my pre-build review widened 1435 (bidi in `clip`); 2 inbox filed | 2638 QML, 0 failed | not run (no image) |
| 2026-12-01 (lead-60) | 53eb114a..HEAD | 9 merged (1397, 1389, 1393, 1417, 1366, 1398, 1394, 1399, 1413); 1423, 1428 open | round 2 on 1393, 1366, 1399, 1413; 17 inbox filed; 25 ROM Manager tickets planned; ADRs 015 A1, 048 A13, A14, A14.6 | 2629 QML, 0 failed (3 gates, one red then green: tst_apps flake) | image 0.0.113 failed in slim, not rebuilt |
| 2026-11-30 (lead-59) | a420a975..HEAD | 10 merged | round 2 on 1309, 1310, 1387; 8 inbox filed; A12.2 | 2629 QML | 0.0.113 build started |
