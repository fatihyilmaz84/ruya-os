# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a turn, Monitors of at most 29 min). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The context window is 400k; a fresh lead starts at about 25 %.

## State after lead-90 (Sonnet 5.5, 2026-12-14/15; focus: the ROM Manager; ended early: the owner's PC crashed and every agent died)

- **Review range:** `9ad34759..HEAD`. Merged and Done: **RUY-1734** (ROM Manager hint bar through `ControlState.resolveHints`; gate GREEN, 2912 passed) and **RUY-1736** (the Delete confirm card, `ManageConfirm.qml` + the shared `RomDoorHost.qml`; merge `fede9056`). RUY-1736's own merge gate was lost in the crash, but `push-main.ps1` ran the full test on the merged `main` afterwards: **ALL GREEN (2942 QML passed, 263 skipped), Linux CI job PASSED**, and `main` is **pushed at `e65e01ad`** (the notes commit; this correction follows it). Still to check: `gh run list -L 3` (clippy and qmllint on GitHub). Remove the RUY-1736 worktree with `scripts\worktree-done.ps1 -Worktree D:\dev\RuyaOS-worktrees\RUY-1736` (branch merged). One snag: the first push-main run hung 9 h in `test-vm-checks.sh` while the PC slept; kill the tree and rerun, and do not let the PC sleep during a gate.
- **Image 0.0.119** (built from `9ad34759` in the worktree `D:\dev\RuyaOS-worktrees\image-0.0.119`, branch `lead/image-0.0.119`; its disk is copied to `output\qcow2\disk.qcow2`). VM queue on it: `vm-roms-check.sh check` 176 PASS, `imageinst` 37, `manage` 74, `roms`, `romlaunch` ALL PASS; with a hot-plugged 128 MiB exFAT stick (by hand) `vm-roms-check.sh scan` 38 PASS, `import` 51 PASS (recorded on RUY-1686, 1744, 1745). No QEMU is running. Delete the image worktree when done (`git worktree remove --force`; the branch holds nothing).
- **Open work, all builders dead, worktrees under `D:\dev\RuyaOS-worktrees\`:**
  - **RUY-1492** (shell import client, `t/RUY-1492-import-client`, Changes Requested round 2): round 1 `d91cb228` reviewed CHANGES_REQUESTED (restart watcher, duplicate JobBook/validProfile code, a late Import answer overwriting a new scan, empty selection); round 2 commit `e7367945` (restart + shared job-list log) exists, the rest unknown. Resume the builder `ab0341a8e742a5bdf` (SendMessage) or a fresh Opus one; then the reviewer's delta check.
  - **RUY-1416** (PW-4a, RomsManage.Play, `t/RUY-1416-play`): Rust door half drafted, UNCOMMITTED (8 files); shell half, kit binding and the ROM Manager's Play not started. Ticket is the spec (Opus review before: Play is executed by the SHELL through one launch path shared with the game page; no Library1/Session1 client in ruya-platform).
  - **RUY-1738** (1738a: the access card, `t/RUY-1738-access-card`): `AccessCard.qml` and host changes drafted, UNCOMMITTED, never tested. Description and review comment are the spec (host branches per door; guest/non-admin requests must show; `failed` re-shows; limit-reached toast only for `always`).
  The uncommitted drafts are unverified: a builder verifies them, never trusts them.
- **Planned next (all reviewed, ticket text rewritten):** RUY-1766 (1738b: the picker, after 1738a), RUY-1767 (`identified b` in the Entry record, service/API, parallel), RUY-1740 (import sheet; blocked by 1492 and 1738; design gaps decided on the ticket; needs a design session for the copy boards), RUY-1741, RUY-1662 (`vm-rom-manager-check.sh`; unblocked: image exists), RUY-1762 (the VM queue must hot-plug a stick or scan/import silently SKIP while the queue says PASS), RUY-1764 (busy cue on the confirm card; design line from the lead), RUY-1763 (mock seams), RUY-1765 (PW-4b DefaultApp: needs an architect amendment of A13.5 first), RUY-1768 (ROM play history), RUY-1733 (add the missing `lint-hint-resolver` to it), RUY-30 (the (service, id) merged job view).
- **Stale canvas:** "RuyaOS ROM Door": the `m-*` error-toast boards and toast copy rows (lead dropped the toast: the app words a refusal itself). Mark them stale; the export in `docs/design/rom-door/` is not changed yet.
- **Docs the next lead applies after the merges (small):** `api/dbus/org.ruyaos.Platform1.xml:404` still says "over the frozen app" (A12.4 amended: not frozen); `rom-manager-door.md`: the wait for the front counts against the 600 s and the card stays up while the delete runs; 04 5.6: the asker's name in "Asked by %1." is the Hub's name for the app (`Shell.titleOfApp`), the card-over-app rules (held while the app is not in front, Guide passes through and the card returns with Cancel focused), `DialogCard.fitAboveHints` "(experimental)". The design reviewer's busy-state text is rejected (RUY-1764 adds a cue).

## Next, in order
1. `git status` clean, `gh run list -L 3` green, remove the RUY-1736 and image-0.0.119 worktrees.
2. Resume the three lanes (1492 round 2, 1416, 1738), up to three at once; the VM check of the shell's own use of the new signals still needs the shell on an image.
3. Then 1766 and 1767 in parallel, then 1740 (design first), 1662 + 1762 (VM), 1741, 1764.
4. Owner questions still open: the Paper Plane server 0.38.0 upgrade; the Turkish toast copy read (RUY-1716). Architect audit: due around lead-93; PW-4b (RUY-1765) is a focused architect question.

## Concerns (ranked)
1. A crash loses every agent: commit builder WIP to its branch at the end of a session (the builders did not).
2. Windows Git Bash hides Linux-only failures of `scripts/test-vm-checks.sh`: any change to it needs the WSL run (RUY-1759); RUY-1762 changes the queue.
3. The shell's QtDBus delivery of the two-argument Closed signals is unverified on Linux until a live shell runs on an image.
4. A worktree's shell build failed on cmd's 8191-character limit (RUY-1492 fixes the stale-types guard: check other modules after it merges).

## Process in lead-90
- **Image from a worktree:** `git worktree add ...\image-<ver> -b lead/image-<ver> main`, copy `image/bib/config.toml`, run `scripts/image-chain.sh <ver>` there with the harness's `run_in_background` (a `nohup ... &` inside `wsl -- bash -lc` dies when the call ends); copy `output\qcow2\disk.qcow2` back to the main checkout. Merges can go on during the 2-3 h. The chain's summary file gets its header at once: wait on `CHAIN OK|CHAIN FAILED`, not on the file. Image build 92 min + disk 35 min (no oci).
- The VM queue needs QEMU free (ask before stopping another session's VM). `vm-queue.ps1` attaches no stick: see RUY-1762.
- Opus pre-build reviews (read-only agents) changed the shape of 1736, 1738, 1416 and 1492 before any build: each had a wrong or missing scope (stale client work, a toast that could not show, a door that cannot launch, a contract with no home): keep them for every boundary ticket.
- An inbox ticket for a duplicate (RUY-1760) and one folded into a ticket (RUY-1761) were cancelled: search `similar:` before filing.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-14 (lead-89) | 17b82187..HEAD | 9 merged (1724, 1742, 1722, 1723, 1737, 1744, 1686, 1720, 1755) | 5 CHANGES_REQUESTED rounds (6 blocking, all fixed), 1 API review, ADR-048 A16 accepted, 14 tickets filed | GREEN (2912 passed; Linux CI job PASSED) | `manage` 72 PASS on 0.0.118 |
| 2026-12-15 (lead-90, ended by a crash) | 9ad34759..fede9056 | 2 merged (1734, 1736); 1492 CHANGES_REQUESTED (3 blocking); 1416, 1738 started | 4 Opus pre-build reviews (4 tickets reshaped), 1736 reviewed by 4 agents (0 blocking), 11 tickets filed (1762-1768 and others) | gate 1734 GREEN (2912 passed); gate 1736 not finished | image 0.0.119: imageinst 37, manage 74, roms-check 176, scan 38, import 51 PASS |
