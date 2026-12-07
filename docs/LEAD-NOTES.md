# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-73 (Sonnet, 2026-12-07; the owner asked for "the ROM Manager"; handed off at 72 % context)

- **Review range:** 88acc89d..HEAD (HEAD = the docs commit holding this file). **Paper Plane `changes` cursor:** 14430.
- **Pushed:** `main` was pushed once at 88acc89d (Linux CI green, RUY-1566 was a flake). **Everything after was being pushed by `push-main.ps1` at handoff (check `git status -sb`: if `main` is ahead of origin, run `scripts\push-main.ps1` first).**
- **Merged this session (gates GREEN unless noted):** 9468cb4f serde_json 1.0.157 (RUSTSEC-2026-0649/0650 had turned every `dev.ps1 test` red: cargo deny), RUY-1568 Kit-2e (kit `LanguageLoader`, `Format.bytes`, `HintShade`, `RuyaKitTestSupport`/WindowGuard), RUY-1552 Kit-2b (GameHeader, PageTitle; gate green on re-run: first run red from the checker fuzz flake, RUY-1579), RUY-1553 Kit-2c (SystemTile) and RUY-1564 Kit-2d (DialogButton) merged together; gate GREEN (2701 QML passed, 384 s). Then a docs commit 8d3e7afa with the design reviewers' 04 fixes (card ring on the art edge, Dialog buttons paragraph, 300 u floor, dimmed primary only until RUY-1574).
- **ROM Manager plan (owner: stays QML with a thin C++ host, no Rust).** The old RM-0 was split after an Opus pre-build review (an app has no build path, test harness, shots path, language loading or lints today): Kit-2e (RUY-1568, done) -> **RM-0a RUY-1408** (harness: `apps/rom-manager` CMake on `RUYAKIT_IMPORT_DIR`, test runner, `dev.ps1` test/shots, lints for `apps/`, i18n, metainfo, draft manifest, `mockClear()`; **in flight**) -> **RM-0b RUY-1569** (frame: tabs, focus rules, state panel; Backlog, needs 1408; set Ready when 1408 is merged) -> RM-1..4 (RUY-1409 needs SystemTile: done; RUY-1410 needs Kit-2f RUY-1574 (in flight); 1411; 1412). Then 1382 (discs key), 1390 (manager door), 1367 (shell import sheet), 1416 (Play).
- **In flight at handoff (builders started late in lead-73; their agents may be gone):** RUY-1408 (Opus builder; worktree `D:\dev\RuyaOS-worktrees\RUY-1408`, branch `t/RUY-1408-rm0a-harness`) and RUY-1574 (Kit-2f, Sonnet; `D:\dev\RuyaOS-worktrees\RUY-1574`, `t/RUY-1574-kit-secondary-dimmed`). Look at `list state="In Progress,In Review"`: if a ticket is In Review, review it (1408: Opus `ruya-reviewer` + design + UX reviewers + api none; 1574: reviewer + design); if still In Progress with no agent, `git -C <worktree> log main..HEAD` and resume or re-dispatch with a fresh builder (the worktree keeps the work).
- **Other Ready/ordered:** RUY-1551 (ADR-052), 1186, 1563, 1565, 1557-1561, 1382; new inbox this session: 1567 (hub flake), 1570 (shots `name:` scan), 1571 (LanguageLoader tests), 1573 (Storage.formatBytes callers), 1575 (GameHeader hardening), 1576 (whos_playing flake), 1577 (InstallPackagePage header), 1578 (cancel sound), **1579 (checker fuzz 5000 ms, high: it reddens gates)**.
- **VM queue (RUY-390):** still no image of main with RUY-1548 and the new check modes (see lead-72 list); build ONE image after the ROM Manager batch merges, then the queue; Dell Hub > Suspend > wake first.
- **Owner decisions:** none open. Owner said (2026-12-07): keep the ROM Manager QML + thin C++ (no Rust).

## Concerns (ranked)
1. Unpushed main; confirm the last gate, then `push-main.ps1` (it re-runs the Linux job: flake RUY-1567 may recur, re-run once).
2. Games hang across Hub Suspend until RUY-1548 is VM- and Dell-verified (no image yet).
3. Kit D-Bus backend (RUY-1407) and the app host are untested on Linux (RUY-1562; RM-0a runs on the host only, Kit-3 RUY-1406 not built).
4. Root `CLAUDE.md` is about 10.9 KB (budget 10): prune one rule when next touched.
5. Four builder lanes at once make gates flake (checker fuzz 5000 ms, tst_whos_playing, tst_quickmenu hub): run three lanes, or fix 1579/1567/1576 first.

## Process in lead-73
- An Opus pre-build review split RM-0 before any builder started and found 10 real gaps (kit pieces still shell-local, no app build path, lints blind to `apps/`, `mockClear`, Backdrop): keep doing this for the first ticket of a new area.
- Merging three kit branches into the same shared files (04, PATTERNS, api-surface, kit CMake, tst_kitgallery) always conflicts: take one branch at a time, merge, then the next; my python resolvers (keep both sides) worked; use `git show :1/:3:` base-vs-theirs word diffs to see what a side added. Gate the batch once.
- Git Bash mangles `/mnt/d/...` arguments to `wsl`: run WSL commands from PowerShell.
- Process: none new to the rules.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-07 (lead-73) | 88acc89d..HEAD | 4 merged (1568, 1552, 1553, 1564, all r1) + serde_json bump | 1 pre-build review split RM-0; 9 spec-gap texts applied; 0 blocking; 12 filed (1567, 1570-1579) | GREEN 2673/2683 QML; one red gate was the checker fuzz flake | none |
| 2026-12-06/07 (lead-72) | 44fbbb35..HEAD | 6 merged (1550, 1547, 1548, 1407, 1405 r1; 1549 r2) | 6 pre-build reviews/audits; 1 blocking (1549 vacuous check); 19 filed | 5 gates GREEN | none |
| 2026-12-06 (lead-71) | 8f65c71c..HEAD | 5 merged (1531-1535) | 4 pre-build reviews; 2 blocking; 12 filed | gate GREEN, Linux CI PASSED | 0.0.115 queue: 18/24 |
