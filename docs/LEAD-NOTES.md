# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-74 (Sonnet, 2026-12-07; the owner asked for a fresh lead; handed off at 62 % context)

- **Review range:** 6cf0a84b..HEAD (HEAD = the docs commit holding this file). **Paper Plane `changes` cursor:** 14454 (read up to there; later entries are the lead-74 tickets below).
- **Pushed:** run `git status -sb` first; if `main` is ahead of origin, `scripts\push-main.ps1` (it also runs the Linux CI job: the new `apps/rom-manager` leg is unproven there, see Concerns).
- **Merged (gates GREEN):** RUY-1574 Kit-2f (SecondaryButton `dimmed`, 2705), RUY-1408 RM-0a (the ROM Manager harness, 2705), RUY-1581 (one dimmed-Accept rule: `ControlState.activate/press`; a held key blocks once; a dimmed tap = `blocked()`, a long press still opens Options) and RUY-1579 (sound fuzz: one 60 s hang guard; it had reddened four gates) merged together, gate 2718. Docs commits f6996f12 and 6ba96775 (04 app-ground rule: an app draws its own plain L0).
- **In flight:** RUY-1569 RM-0b (the frame), Sonnet builder (agent `af526c5606cfcd574`, may be gone); worktree `D:\dev\RuyaOS-worktrees\RUY-1569`, branch `t/RUY-1569-rm0b-frame`, commits 9315d52f (RUY-1585: one `TestThemeSource` in RuyaKitTestSupport) and 75a5c65d (the frame); ticket In Progress at handoff. If it is In Review: `ruya-reviewer` + `ruya-design-reviewer` + `ruya-ux-reviewer` (new flow); if still In Progress with no agent and the worktree quiet, `git log main..HEAD`, then resume or re-dispatch (the worktree keeps the work). Its Outcome closes RUY-1585 too.
- **ROM Manager next:** RM-1 RUY-1409 and RM-3 RUY-1411 need RUY-1569; **RM-2 RUY-1410 also needs RUY-1583** (GameHeader: three TR buttons reach x 1108 at 1080p, 12 u from the art; the lead must decide wrap, shrink to 280 u, or shorter TR copy before dispatch). RM-1 reads `discs`: plan RUY-1382 item (1) first (the `discs u` key in Entry and ManageEntry, XML first, API reviewer; see its lead-72 comment). RM-4 RUY-1412. Then 1390 (needs the A15 chain), 1367, 1416.
- **Ready/filed this session:** RUY-1586 (test-suite audit, Ready: the owner asked "are we running unnecessary tests?"; the gate's VM check lint took 800 s of a 1574 s run: start there), 1582 (lead docs: mark kit-internal components in 04 §5), 1583, 1584 (ChoiceRow shares the activate rule), 1585 (inside 1569). Older: RUY-1551 (ADR-052), 1186, 1563, 1565, 1557-1561, 1567-1578, 1380s.
- **VM queue (RUY-390):** unchanged, still no image of main with RUY-1548 and the new check modes (lead-72 list); build ONE image after the ROM Manager batch merges, then the queue; Dell Hub > Suspend > wake first.
- **Owner decisions:** none open. The owner (2026-12-07): ROM Manager stays QML plus a thin C++ host, no Rust (RUY-1408's Outcome records it).

## Concerns (ranked)
1. Games hang across Hub Suspend until RUY-1548 is VM- and Dell-verified (no image yet).
2. The app's Linux CI leg (`ci.yml`, `ci-shell-linux.sh`): the lead-74 push ran the Linux shell job and it PASSED (2718 QML, 8 min, image cached) with the app leg included; GitHub Actions itself was not watched (`gh run list -L 3`).
3. Kit D-Bus backend (RUY-1407) and the app host are untested on Linux (RUY-1562; Kit-3 RUY-1406 not built; the Flatpak manifest is a draft).
4. Shots from parallel lanes collide (RUY-682, still biting); three lanes make gates flake (tst_wallpaper `copy_limit` red once under load, tst_whos_playing RUY-1576, tst_quickmenu hub RUY-1567).
5. Root `CLAUDE.md` is about 10.9 KB (budget 10): prune one rule when next touched.

## Process in lead-74
- `stop_session` said "idle" about an old lead whose builders were still running: look at `ListAgents` and the worktrees' file times before starting a lead; the old lead's builders died with it, so resume them from their worktrees (a fresh builder checks the commits against the ACs, fixes, hands over).
- `merge-gate.ps1 -Worktree` needs the quoted path in the PowerShell tool; from Git Bash the backslashes vanished and it ran a full test for nothing. Stale `bash.exe` of a finished builder lock `worktree-done` ("Permission denied"): stop them, then `-Leftovers -Remove`.
- A Sonnet lead shaping a rule ("block at the button") caused a real regression the reviewer caught (RUY-1581 round 1): for behaviour changes, name the interaction cases (tap, hold, repeat) in the pre-build review.
- `get` prints the whole description every time: read a ticket once, not per decision. Process: none new to the rules.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-07 (lead-74) | 6cf0a84b..HEAD | 4 merged (1574, 1408 r1; 1581, 1579 r2) | 3 blocking (1581 long-press regression and key repeat; 1579 one-copy); 8 filed (1581-1586, test-support, ChoiceRow) | GREEN 2705, 2705, 2718; two red gates were the fuzz flake | none |
| 2026-12-07 (lead-73) | 88acc89d..HEAD | 4 merged (1568, 1552, 1553, 1564, all r1) + serde_json bump | 1 pre-build review split RM-0; 9 spec-gap texts applied; 0 blocking; 12 filed | GREEN 2673/2683 QML | none |
| 2026-12-06/07 (lead-72) | 44fbbb35..HEAD | 6 merged (1550, 1547, 1548, 1407, 1405 r1; 1549 r2) | 6 pre-build reviews/audits; 1 blocking; 19 filed | 5 gates GREEN | none |
