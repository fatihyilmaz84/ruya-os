# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up merged worktrees with `scripts\worktree-done.ps1` or reuse them with `scripts\worktree-reuse.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-77 (Sonnet, 2026-12-08/09; owner: "ROM Manager first", all work done by 00:30)

- **Review range:** 9d91294b..HEAD. **Paper Plane `changes` cursor:** read `changes` from RUY-1611 on. Paper Plane server is 0.38.0 upstream (Telegram/notification changes only); ours is older: the owner's call.
- **Merged in one batch, one full `test` on the combined main: ALL GREEN (2735 QML, 171 app tests, 1837 s wall):** RUY-1611 + 1587 (RomEntries coalesces EntriesChanged), 1454 (library lists the image's `ruyaos` installation), 1455 part A (launch record keyed by (profile, scope), Roms.HeldChanged, ruya-session grants after identify; ADR-048 A15 amendment (j) committed), 1614 RM-2b (Fix match sheet; kit TextEntry now uses `ControlState.once`). All code-reviewed APPROVE (Opus on 1455); 1455 API review no blockers; 1614 design and UX no blockers.
- **In flight, not merged:** RUY-1588 (frame UX: Try again busy, Settings survives a failed ListSystems) on branch `t/RUY-1588-rm-frame-ux` commit 061ed709, worktree `D:\dev\RuyaOS-worktrees\RUY-1611` (the reused warm lane), In Review, **partial**: its full test was red only on the load flake RUY-1637; re-run `test` on a quiet machine, then `ruya-reviewer`, merge. Worktrees RUY-1454, RUY-1455 and RUY-1609 are merged: remove with `worktree-done.ps1` (or reuse). No image built tonight: image 0.0.116 is older than these merges.
- **Dispatch next (ROM Manager path to the console):**
  1. **RUY-1630** (EndLaunch at the first of unit end or scope end, samples use HeldChanged, adopted runs resend their record after a ruya-platform restart). Opus build and review, API reviewer.
  2. **RUY-1368** (first-party delivery from the image: extension and apps in `/usr/lib/ruyaos/flatpak`, `ruyaos.conf`; lead-owned, needs an Opus pre-build review) then **RUY-1457** (blocked by 1630 and 1368) then the VM runs, then **RUY-1390** (open the manager door). Then Kit-3 RUY-1406 and shell cards RUY-1367.
  3. Build one image of main, run the queue in **RUY-1638** (romlaunch, perms, library `image`, roms import rate, sleep RUY-1619/1620).
  4. Follow-ups filed tonight: RUY-1634 (Fix match: Back one level, Working state, wording, picker empty state), 1635 (catalogue with extensions: contract, Opus pre-review), 1633 (conformance second instance), 1636, 1637 (`test_card_geometry(720p)` flake, 3 lanes), 1632 (shared coalescer only if the VM log shows a burst). Older: RUY-1593, 1594, 1421, 1614-family done.
- **Owner decisions open:** upgrade the Paper Plane server to 0.38.0; WSL vhdx off the USB drive (RUY-957); kill the 3 old `python3.exe -` stubs and run `worktree-done.ps1 -Leftovers -Remove` for RUY-1531 / RUY-1581 (the classifier denies the lead). Asked tonight, no owner input needed to finish.

## Concerns (ranked)
1. The ROM Manager still has no path to the console: 1630 -> 1368 -> 1457 -> VM -> 1390 is a chain of about five tickets plus an image build; the Opus reviews and VM runs are the long pole, not the code.
2. Sleep rule not Dell-verified (RUY-1619, 1620).
3. Gates flake under load (RUY-1637, 1628, 682, 1576): with four lanes the builders' own `test` runs were red or 35 min. A batched merge plus one test on main (tonight) was the only way to fit the window: RUY-1605 should make it routine.
4. Root `CLAUDE.md` is about 10.9 KB (budget 10), this file about 6 KB: prune when next touched.

## Process in lead-77
- **Batch the merges:** per-merge gates (about 25 min each with 4 lanes) do not fit a 3 h window; merge all approved branches, run one full `test` on main, then `push-main.ps1` (RUY-1605).
- **Opus pre-review split a ticket:** RUY-1455 became A and B (RUY-1630) before dispatch; the review also found the sample regression (record now arrives after identify) that the API reviewer re-found: chip8 `HELD_TRIES` 5 until 1630.
- **Builders mis-read a deadline** as their own wrap-up and stopped their `test` early (1454); give a clock time and "never stop a green test to meet it".
- **A reused warm worktree** let a normal RM ticket finish round 1 in about 60 min; fresh Rust worktrees took 80-95 min.
- A ticket's description with literal `\n` text hid its criteria from Paper Plane's Ready rule; `update description` with real newlines fixed it.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-09 (lead-77) | 9d91294b..HEAD | 5 merged (1611+1587, 1454, 1455 A r2, 1614 r2), 1 partial (1588) | 2 blocking found by review, both fixed; 11 filed (1630-1638) | GREEN 2735 + 171 app, one run on the combined main | none (image not built) |
| 2026-12-08 (lead-76) | 61199ad8..9d91294b | 9 merged | 12 blocking, all fixed; about 30 filed | GREEN 2734 | 0.0.116: boot, roms, library, store, conformance PASS; sleep pass 2 FAIL (1619) |
