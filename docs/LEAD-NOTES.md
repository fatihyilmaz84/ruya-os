# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-75 (Sonnet, 2026-12-07/08; the owner said "focus on the ROM Manager"; all lanes finished and merged; no worktree or builder left running)

- **Review range:** 61199ad8..HEAD (HEAD = the docs commit holding this file). **Paper Plane `changes` cursor:** read `changes` from RUY-1569 on.
- **Pushed:** run `git status -sb`; if `main` is ahead of origin, `scripts\push-main.ps1` (the Linux CI job runs when `shell/**` changed).
- **Merged this session (all gates GREEN, 2718 QML):** RUY-1569 RM-0b frame (+1585), 1591 (importer `discs` into the index), 1590 (`discs u` served in GameData1/Platform1, `roms::discs` deleted), 1411 RM-3 Import tab (r2), 1412 RM-4 Settings tab (r2), 1592 (kit: `ControlState.once` is the one press-once rule; DialogButton, SettingRow, ToggleRow, ChoiceRow use it; `KeySender` in RuyaKitTestSupport sends real auto-repeat).
- **Dispatch next (all unblocked):**
  1. **RUY-1595** (Ready, simple): delete the app-local held-A guards (RM-3: RomImportPage, RomCancelDialog, RomJobRow; RM-4: RomSettingsPage forwardTo/isHeldAccept) and the shell's two private copies (RemapPage:106, TrustRow:102); install `keySender` in the shell and apps test runners.
  2. **RM-1 RUY-1409** (needs a "Lead review before the build" comment; Sonnet normal): Systems tab and one-system grid; fold in **RUY-1587** (per-page failed sentence "ROM Manager can't load these games.", tests: Down returns to the remembered tile, ImportAvailable reply-vs-signal order, first row y 258, `pushRequested`). Name the cases in the review: which job kinds, which rows change visibility, held/dimmed/finished-while-open.
  3. **RUY-1583** (Ready): GameHeader copy-budget test, TR "Başka eşleşme…"; before **RM-2 RUY-1410**. Shots from two lanes collide (RUY-682): run them one at a time.
  4. RM-2 after 1409 and 1583.
- **Plan next (the app cannot run on the console until these land):** Kit-3 RUY-1406, the manager door RUY-1390 (complex, needs the A15 chain), first-party delivery RUY-1368, `vm-rom-manager-check` RUY-1421, PW-4 RUY-1416. Each gets an Opus pre-build review.
- **Inbox to triage:** 1588 (Try again cue, door timeout, Settings survives ListSystems failure), 1589 (Back cue at a tab root; kit SettingsPane plays Sfx.back there), 1593 (Import: cancel-card clause, age helper in the kit, StatePanel max width), 1594 (SettingRow dimmed -> blocked(), language-reactive Format, header count vs ListLocations, role hint on the door, DeleteArtwork dialog), 1586 (test-suite audit, Ready), 1584 (ChoiceRow dimmed rule), a `rom-reader` sample printing `discs`, `revert-check.ps1` has no `-Mode apps`/`kit`, `shots` summary hides the apps' result when a shell shots function loses activation.
- **VM queue (RUY-390) and the image:** build ONE image of `main` as the first job of the next session (nothing is in flight; the services batch and RUY-1548 are unverified, no image has them), with light lanes (app-only) so gates do not fight the build. Order: reset the VM and Dell ROM collections (`/var/lib/ruyaos/gamedata/index.json`, `roms/*`; an index written before RUY-1591 has no `discs`) -> `image-chain.sh` -> `make-disk.sh qcow2` -> `smoke-test.ps1` -> `vm-roms-check` import and seed, `vm-library-check roms`, `scripts/conformance.sh` on Linux (two new `discs` cases never ran on the host) -> oci-archive update of the Dell -> Dell Hub > Suspend > wake (RUY-1548) -> `free-space.ps1`. No ISO (nothing installer or first-boot).
- **Owner decisions:** none open. The owner (2026-12-07): ROM Manager stays QML plus a thin C++ host, no Rust.

## Concerns (ranked)
1. Games hang across Hub Suspend until RUY-1548 is VM- and Dell-verified (no image yet).
2. The ROM Manager has no path to the console (Kit-3, door 1390, delivery 1368); everything is host-verified against the kit mock.
3. Shots from parallel lanes collide (RUY-682); gates flake under load (tst_whos_playing RUY-1576, tst_quickmenu hub RUY-1567).
4. Root `CLAUDE.md` is about 10.9 KB (budget 10) and this file is about 7 KB (budget 6): prune when next touched.

## Process in lead-75
- An Opus pre-build review of a contract ticket (RUY-1590) corrected the plan (a name-based disc rule miscounts a mixed m3u; ListRoms was missing): always run it on contract tickets.
- Reviewers' blocking findings were the cases the pre-build comment did not name (rom-move jobs in the job list, a pane that needs `reflow()` when rows change visibility, a press-once rule copied three times). Name job kinds, visibility changes and "is this rule already in the kit?" next time.
- `merge-gate.ps1 -Worktree "<quoted path>"` in the PowerShell tool, in the background; it reuses a green builder run only when `main` differs in `docs\*.md` alone, so a branch cut before other merges costs a full test (about 5-8 min).
- `update state=Ready` refuses a description without a heading exactly `## Acceptance criteria`.
- Merge conflicts in `rommanager_*.ts` are location lines only: take HEAD's side, the lint refreshes them. Process: none new to the rules.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-07/08 (lead-75) | 5d39aff5..HEAD | 6 merged (1569+1585 r1, 1591 r1, 1590 r1, 1592 r1, 1411 r2, 1412 r2) | 3 blocking found by review (rom-move jobs, reflow, held-A copies), all fixed; 3 spec gaps landed; about 20 filed (1587-1589, 1593-1595) | GREEN 2718 on every gate | none (image build is the next job) |
| 2026-12-07 (lead-74) | 6cf0a84b..HEAD | 4 merged (1574, 1408 r1; 1581, 1579 r2) | 3 blocking; 8 filed | GREEN 2705, 2705, 2718 | none |
