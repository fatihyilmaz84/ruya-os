# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-75 (Sonnet, 2026-12-07; the owner said "focus on the ROM Manager with new tickets"; handed off at 61 % context with four lanes in flight)

- **Review range:** 5d39aff5..HEAD (HEAD = the docs commit holding this file). **Paper Plane `changes` cursor:** read `changes` from RUY-1569 on (entries before it were seen in lead-74).
- **Pushed:** run `git status -sb` first; if `main` is ahead of origin, `scripts\push-main.ps1` (Linux CI job included; the apps leg passed in lead-74).
- **Merged (gates GREEN):** RUY-1569 RM-0b (the frame) with RUY-1585 (one TestThemeSource), gate 2718; RUY-1591 (importer disc count into the index: `Set::discs` -> wire -> required index field; `ruya_ids::check_disc_count`). Docs dd4dcb70 (04 5.6 type steps, per-page failed sentence).
- **In flight (all four report to this session; if the agents are gone, resume from the worktrees: `git log main..HEAD`, then re-dispatch `ruya-builder` with the ticket and the round list below):**
  1. **RUY-1592** kit: DialogButton, SettingRow, ToggleRow act once per press (ControlState helper + a real auto-repeat sender in RuyaKitTestSupport). Worktree `RUY-1592`, branch `t/RUY-1592-press-once`, Sonnet builder, round 1. **Merge this first.**
  2. **RUY-1411** RM-3 Import tab: CHANGES_REQUESTED round 2 sent (rom-move jobs filtered, kit GroupLabel, TR `%38`, refusal words, stale caption, failed ListJobs state, empty-label cancel words). Worktree `RUY-1411`, branch `t/RUY-1411-rm3-import`. After RUY-1592 merges: tell the builder to rebase and DELETE its three app-local held-A guards (RomImportPage, RomCancelDialog, RomJobRow) and test with the kit's auto-repeat sender. Reviewer: delta only.
  3. **RUY-1412** RM-4 Settings tab: CHANGES_REQUESTED round 2 sent (`pane.reflow()` missing, 720p off note blanks the page; two 04 texts; extra Credits shot). Worktree `RUY-1412`, branch `t/RUY-1412-rm4-settings`. After RUY-1592: drop its held-A guard (forwardTo) the same way. Merge conflicts with RUY-1411 expected in the two .ts files, RomPage.qml, RomManagerApp.qml, CMakeLists, 04 5.6 (the second to merge resolves; `lconvert` recipe in LEAD.md 4b.1).
  4. **RUY-1590** (discs part b, public API, Opus builder, round 1): serve `discs u` in GameData1/Platform1 records, delete ruya-library `roms::discs`. Worktree `RUY-1590`, branch `t/RUY-1590-discs-served`. Reviews: Opus `ruya-reviewer` + `ruya-api-reviewer`. After it merges, RM-1 can be dispatched.
- **ROM Manager next:** RM-1 RUY-1409 (needs 1590; also fold RUY-1587: per-page failed sentence "can't load these games", tests for Down returning to the remembered tile and the ImportAvailable reply-vs-signal order, first row y 258) -> RM-2 RUY-1410 (needs RM-1 and **RUY-1583**, Ready: GameHeader copy budget, TR Fix match word "Başka eşleşme…", a kit geometry test; dispatch with RM-1 or right after) -> RM-1/2 need Opus? no, Sonnet normal. Then RUY-1390 (open the manager door, complex, needs the A15 chain), RUY-1416 (PW-4), RUY-1421 (vm-rom-manager-check), RUY-1368 (first-party delivery), Kit-3 RUY-1406: the app cannot run on the console until 1406, 1390 and 1368 land; plan them next (Opus pre-build reviews).
- **Filed this session (inbox, all `owner:lead` or builder):** 1587 (RM-1 carry-overs), 1588 (frame UX: Try again cue, door timeout, Settings survive ListSystems failure), 1589 (design question: cue for Back at a tab root), 1593 (Import follow-ups: kit SettingsPane Sfx.back at root, cancel-card clause, age helper, StatePanel max width), 1594 (Settings follow-ups: SettingRow dimmed->blocked, Format reactive, header count vs ListLocations, role hint on the door, DeleteArtwork dialog). Also RUY-1584 (ChoiceRow) relates to 1592; 1586 (test-suite audit) still Ready.
- **VM queue (RUY-390):** comment added: `vm-roms-check import and seed`, `vm-library-check roms` for RUY-1591; **reset the VM and Dell ROM collections (`/var/lib/ruyaos/gamedata/index.json`, `roms/*`) first**. Still no image of main with RUY-1548 and the new check modes; build ONE image after the ROM Manager batch merges.
- **Owner decisions:** none open.

## Concerns (ranked)
1. Games hang across Hub Suspend until RUY-1548 is VM- and Dell-verified (no image yet).
2. The ROM Manager has no path to the console yet (Kit-3 RUY-1406, door RUY-1390, delivery RUY-1368); everything is host-verified against the kit mock. Plan these before RM-2 ends.
3. Held-A auto-repeat was a real kit bug (DialogButton, SettingRow, ToggleRow): RUY-1592 fixes it once; do not accept app-local guards afterwards.
4. Shots from parallel lanes collide (RUY-682); gates flake under load (fuzz RUY-1579 fixed; tst_whos_playing RUY-1576, tst_quickmenu hub RUY-1567).
5. Root `CLAUDE.md` is about 10.9 KB (budget 10): prune one rule when next touched.

## Process in lead-75
- The Opus pre-build review of a contract ticket (RUY-1590) found the plan was wrong (a name rule that miscounts a mixed m3u; ListRoms left out): always run it on contract tickets; it took 3 minutes and saved a bad merge.
- The lead-74 lesson held: the RM-3/RM-4 pre-build comments named the interaction cases (tap, hold, dimmed, finished-while-open), and the reviewers' blocking findings were the cases that were not named (rom-move jobs, reflow). Next time name "which job kinds, which rows change visibility" too.
- `merge-gate.ps1 -Worktree "<quoted path>"` in the PowerShell tool, in the background; the gate for a Rust-only branch reuses the builder's green run (fast).
- Update tool: the ticket description needs a heading exactly `## Acceptance criteria` or `update state=Ready` refuses (use `override=` with a reason only when the text is right but the heading differs).
- Process: none new to the rules.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-07 (lead-75) | 5d39aff5..HEAD | 2 merged (1569+1585 r1, 1591 r1); 1411, 1412 round 2; 1590, 1592 building | 3 spec gaps landed (04); 1411: 2 blocking, 1412: 1 blocking; 12 filed | GREEN 2718 (1569 gate); 1591 reused the builder's run | none |
| 2026-12-07 (lead-74) | 6cf0a84b..HEAD | 4 merged (1574, 1408 r1; 1581, 1579 r2) | 3 blocking; 8 filed | GREEN 2705, 2705, 2718 | none |
