# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a turn, Monitors of at most 29 min). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The context window is 400k; a fresh lead starts at about 25 %.

## State after lead-91 (Sonnet 5.5, 2026-12-15; focus: the ROM Manager; written at 60 % context)

- **Review range:** `e65e01ad..HEAD`. Pushed: `main` at `b717c338` (Linux CI job PASSED; GitHub run queued: `gh run list -L 3`). Merged and Done in lead-91: **RUY-1492** (import client + ImportSession, reviewed twice) and **RUY-1738** (the access card, 4 reviews, 0 blocking; gate GREEN, 3013 passed). RUY-1736's own gate was red once (LNK1104 file lock + a `tst_sounds` timing flake under load), then the old lead's `push-main` ran the full test green.
- **In flight (worktrees under `D:\dev\RuyaOS-worktrees\`; check `git -C <wt> log main..HEAD` and the ticket state before dispatching into one; the builders' hand-backs arrive in the lead session that dispatched them):**
  - **RUY-1416** (Play, folder `RUY-1416`, branch `t/RUY-1416-play`): round 1 CHANGES_REQUESTED (a second play re-points the open picker). Round 2 sent to the builder (agent a1d0476e30e5b69e2): merge main first (conflicts in Platform1.xml, 03, 04), the picker guard, **Play answers `failed` unless the asking app is the front app** (lead decision), the api-surface.md row, nits. Then the reviewer's delta check, then merge.
  - **RUY-1766** (the picker; folder `RUY-1738`, branch `t/RUY-1766-access-picker`, commit `334bc045`): builder done, In Review; four reviewers dispatched (code Opus, design, UX, API), verdicts land on the ticket. Judge the deviations: hash read limit 2 to 16, no Y Search hint, search filters on Done, the GlassSheet kit fix (glassOpaque), the `SearchText` singleton, a renamed test. Expect 03 and CMakeLists conflicts with 1416 and 1767.
  - **RUY-1767** (`identified b`; folder `RUY-1492`, branch `t/RUY-1767-identified`, Sonnet builder agent ad12a38c4ef573270): building. Then the API reviewer and a code review.
  After each merge: `merge-gate.ps1 -Worktree <wt>` (a full test when main moved), then one `push-main.ps1`. **Do not let the PC sleep during a gate or a push** (a sleep stalled a gate; an earlier push hung 9 h).
- **Filed in lead-91:** RUY-1769 (AppGate unixUser: validProfileId), **RUY-1770** (the access queue head: an unshowable or background-app request must not block newer ones; after 1766), RUY-1771 (access card polish: Back counts as a refusal wording, retry-line shots, roms.md guest clause), **RUY-1772** (lead decision: does the limit-reached toast bypass "Don't interrupt games"), RUY-1773 (the instance ROM cap needs its own AnswerAccess status: the toast lies today). RUY-1764 got the "Play pending cue" gap. **Still to file from the reviews:** RUY-1766's inbox lines (Guide does nothing while a TextEntry is open; no Y action in the shell for "Search"; the "keeps no choice" guest rule exists in C++ and QML; a 2-match picker leaves the 908 u sheet mostly empty) and RUY-1416's (the manager's picker opens over Home, not over the app; tst_kitgallery sample text; the 0xC0000005 crashes under load; refusal while the shell is covered or in setup).
- **Image worktree** `D:\dev\RuyaOS-worktrees\image-0.0.119` has a broken gitdir: delete the folder, `git worktree prune`, `git branch -D lead/image-0.0.119`. Its disk is `output\qcow2\disk.qcow2`. VM queue ticket: RUY-1638 (comments list 1492 and 1738 checks); build one image after this batch merges.
- **Stale canvas:** "RuyaOS ROM Door": the `m-*` error-toast boards and toast copy rows (the toast was dropped). `docs/design/rom-door/` is unchanged.
- **Docs still to apply:** `rom-manager-door.md`: the wait for the front counts against the 600 s and the card stays up while the delete runs; check what 04 5.6 still lacks ("Asked by %1." is `Shell.titleOfApp`).

## Next, in order
1. `git status` clean; `git worktree list`; `gh run list -L 3`.
2. Finish the three lanes above (reviews, round 2, merges, gates, one push).
3. Then RUY-1770 and 1773 (after 1766/1416), 1740 (import sheet: a design session for the copy boards first; 1492 and 1738 are merged), 1662 + 1762 (VM check script and the queue stick), 1741, 1764, 1771, 1763, 1765 (PW-4b DefaultApp: architect amendment of A13.5 first), 1768, 1733, RUY-30.
4. Owner questions open: the Paper Plane server 0.38.0 upgrade; the Turkish toast copy read (RUY-1716). Architect audit due around lead-93.

## Concerns (ranked)
1. A crash or a PC sleep loses or stalls agents: builders commit WIP; no sleep during a gate.
2. Full tests crash rarely (0xC0000005 in Qt Multimedia/FFmpeg start: tst_quickmenu, tst_input_route_windows) and `tst_sounds` flakes at double load: four lanes plus a gate is too much CPU; run at most three.
3. Windows Git Bash hides Linux-only failures of `scripts/test-vm-checks.sh` (RUY-1759); RUY-1762 changes the queue.
4. The shell's QtDBus side (import client, owner watcher, access and play) is unverified until a live shell runs on an image.

## Process in lead-91
- Two lead sessions overlapped: the old lead saw my builders' commits and wrote "builders survived the crash". When starting while another lead session is idle, message it first and say who owns which worktrees.
- `worktree-reuse.ps1` keeps the old folder name for the new branch (folder `RUY-1738` holds 1766, `RUY-1492` holds 1767): say so in the builder brief.
- A review wave on a UI ticket (code, design, UX, API) takes 10-50 min; on 1738 it gave 0 blocking items and 5 filed tickets, on 1416 only the Opus code reviewer found the real blocker.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-14 (lead-89) | 17b82187..HEAD | 9 merged (1724, 1742, 1722, 1723, 1737, 1744, 1686, 1720, 1755) | 5 CHANGES_REQUESTED rounds (6 blocking, all fixed), 1 API review, ADR-048 A16 accepted, 14 tickets filed | GREEN (2912 passed; Linux CI job PASSED) | `manage` 72 PASS on 0.0.118 |
| 2026-12-15 (lead-90, ended by a crash) | 9ad34759..fede9056 | 2 merged (1734, 1736) | 4 Opus pre-build reviews, 11 tickets filed | gate 1736 lost; push-main GREEN | image 0.0.119: imageinst 37, manage 74, roms-check 176, scan 38, import 51 PASS |
| 2026-12-15 (lead-91) | e65e01ad..b717c338 | 2 merged (1492, 1738); 1416 round 2, 1766, 1767 in flight | 1492: 1 review round (3 blocking fixed); 1738: 0 blocking, 5 tickets filed | GREEN (3013 passed; Linux CI job PASSED) | none (image pending the batch) |
