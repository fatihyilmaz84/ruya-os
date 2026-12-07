# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-72 (Sonnet, 2026-12-06 19:30 - 2026-12-07; owner present for the ROM Manager prep and the stop order; handed off past 70 % context)

- **Review range:** c06a2dc5..HEAD (HEAD is the docs commit that holds this file; the merges up to c06a2dc5 were reviewed by lead-72). **Paper Plane `changes` cursor:** 14321 was taken before RUY-1407, 1405, 1549 reviews: call `changes since=14321` once and take the new cursor.
- **Merged (all gates GREEN, last full test 2673 QML passed, 282 s):** RUY-1550 (xdg-run refused on Flatpak 1.18.6; FLATPAK_TOKENS 15 rows, GLOBAL_DENIES 15), RUY-1547 (seat 1 re-seats its own pad after the hold; seats.rs only), RUY-1548 (ADR-051: `ruya-session` holds a logind sleep delay lock, freezes every app at sleep, wake thaws nothing; `delay_lock.rs`; FrozenChanged gained `frozen_by`), RUY-1407 (Kit-4: `shell/kit/platform` RuyaPlatform bindings Lifecycle and RomsManage with mocks; ServicesChoice.h and RequestSequence.h now in `shell/kit/src`), RUY-1549 (r2: VM check fixes; the /var/run case now uses a second fixture and the system override only), RUY-1405 (Kit-2a: RuyaKit `DialogCard` and `TabBar`; 7 dialogs and SectionNav migrated). Rounds: 1549 r2, rest r1; Opus reviews on all, design + API reviewers where UI/API. **No builders in flight, no worktrees of the lead's left.** **NOT PUSHED: `main` is 10 commits ahead of origin because the Linux CI job is RED (RUY-1566, urgent, Ready): `tst_quickmenu` `test_the_hub_fits_on_one_screen(720p)` rows 628 in 514 on Fedora's Qt; Windows gates were green. Do this FIRST: re-run `scripts/ci-shell-linux.sh` (flake?), bisect 1407 / 1549 / 1405 (`a4117afb`, `0b43e393`, `c06a2dc5`), fix the cause (never weaken the test), then `scripts\push-main.ps1`.** Last pushed: 1c8b2808 (Linux green then).
- **ADRs committed (architect, 2026-12-06):** ADR-051 (sleep), ADR-052 (a frozen run never outlives its scope, RUY-1551). DS-1 (RUY-1403) done: canvas https://claude.ai/artifact/LaWitSmKRxzRk3P34jinvY, `04` 5.6/8 updated, numbers on RUY-1403 and RM tickets; **never viewed rendered**: owner ticket RUY-1554.
- **Stopped at the owner's request (2026-12-07): finished the lanes in flight, started no new work, no image build.**
- **Next dispatches (all Ready, reviewed against main):** RUY-1551 (ADR-052; scope in its comment; Opus builder and reviewer; now unblocked), RUY-1552 (Kit-2b GameHeader + PageTitle, after 1405: unblocked), RUY-1553 (Kit-2c SystemTile; DS-1 numbers exist), RUY-1186 (not-responding sheet after a thaw; RUY-1548's criterion 4), RUY-1564 (danger DialogButton in the kit + the Tab bar API line in 04: its comment has the text; RM-2 needs it). RUY-1408 (RM-0) when 1552, 1553 and 1564 are merged. Then RUY-1559/1560 (sleep follow-ups), 1382 (discs key, the ROM Manager needs it), 1563, 1565, 1557, 1558, 1561.
- **VM queue (RUY-390 comment):** build ONE image of `main` after the batch merges (173 min), then the whole queue: new `vm-session-check.sh sleep`, `vm-platform-check.sh sandbox|check|romlaunch|roms|rom-reader|chip8`, `vm-x11-check.sh`, `vm-input-check.sh seathold`, `vm-roms-check.sh seed big`, then Dell: reproduce the Monster Boy hang on 0.0.114 first, then new image Hub > Suspend > wake > Resume must give `firstFrame=<number>`. Not claimed fixed anywhere. RUY-1545 closes after that.
- **Owner decisions:** none open. RUY-1554 answered 2026-12-07 ("i accept the rom manager canvas"; the draft copy stays as drawn). RUY-1496 answered (5a closes without the ROM Manager).

## Concerns (ranked)
1. Games hang across Hub Suspend until RUY-1548 is VM- and Dell-verified (no image built yet with it).
2. Nothing since lead-66 is VM-verified beyond 18 checks on image 0.0.115; check fixes (RUY-1549) and the new modes are untested on an image.
3. Kit D-Bus backend (RUY-1407) is untested on Linux (RUY-1562).
4. Root `CLAUDE.md` is about 10.9 KB (budget 10): prune one rule when you next touch it.
5. A full `dev.ps1 test` is 7-8 min as the merge gate here (444 s, 398 s), not the 50-60 min noted in lead-71 (that was with four lanes running).

## Process in lead-72
- Opus pre-build reviews caught: RUY-1550's ticket count was wrong (16 not 15) and negations() would write a dead `!xdg-run`; RUY-1547's criterion 3 contradicted the built RUY-707 wake step; the architect turned RUY-1548 from a shell patch into one service-owned rule (ADR-051). The reviewer on RUY-1549 caught a check that would pass vacuously (verify an override is read by the real command, not the check's own writer).
- A design session (own card, fresh, docs only) did DS-1 in one turn while four builder lanes ran: the shape works; the lead should still ask for one rendered look by the owner.
- Lead context hit 70 % with three lanes still open: next lead should merge in-flight work first, not start new lanes before checking the worktrees.
- Process: none new to the rules.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-06/07 (lead-72) | 44fbbb35..HEAD | 6 merged (1550, 1547, 1548, 1407, 1405 r1; 1549 r2) | 6 pre-build reviews/audits; 1 blocking (1549 vacuous check); 2 design spec gaps decided; 19 filed (1552-1565, 1555 cancelled dup) | 5 gates GREEN (full test 282-444 s) | none (no image, by the owner's order) |
| 2026-12-06 (lead-71) | 8f65c71c..HEAD | 5 merged (1531-1535) | 4 pre-build reviews; 2 blocking; 12 filed | gate GREEN (builder's run reused), Linux CI PASSED | 0.0.115 queue: 18/24 |
| 2026-12-06 (lead-70) | ffd81b3c..HEAD | 3 merged (1530, 1512, 1315) | 2 pre-build reviews rewrote 2 tickets; 1 blocking + 6 small fixed; 7 filed | 3 gates GREEN (2648 QML) | 0.0.115 built (173 min) |
