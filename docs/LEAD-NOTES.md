# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up merged worktrees with `scripts\worktree-done.ps1` or reuse them with `scripts\worktree-reuse.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-78 (Sonnet, 2026-12-09; owner: "focus on the ROM functionality"; handed off at 66 % context)

- **Review range:** c61fefc3..HEAD. **Paper Plane `changes` cursor:** 14929 (read from there).
- **Merged on main and PUSHED (e25d3d08; `push-main.ps1` ran the full `test`: GREEN; its WSL Linux CI job did not run because the image gate build was running: check GitHub CI with `gh run list -L 3`):** RUY-1641 (chip8 waits for HeldChanged; WSL `ci-samples-linux.sh` green), RUY-1630 (Manage.EndLaunch; Opus + API review APPROVE; WSL conformance 32 cases PASS), docs commits (04 state-panel text, ADR-048 A15 amendment (k), may_notify doc). `push-main.ps1` runs the full test itself (or `merge-gate.ps1` first).
- **In flight (the builder notifies the lead session; if it is gone, look at Paper Plane):**
  1. **RUY-1643** (image: the `ruyaos` Flatpak installation), worktree `D:\dev\RuyaOS-worktrees\RUY-1611`, branch `t/RUY-1643-image-ruyaos-installation` at 8565c175 (builder 48647794 + the lead's two review fixes), **Changes Requested, round 2 to dispatch (Opus builder, then Opus delta review)**. The lead's WSL gate (99 min, the SDK install alone took over an hour on a loaded WSL): the `flatpak-platform` stage PASSES (2 refs, no remote, read-only clean, 2.2G); the **bwrap gate FAILS** inside `podman build` (`bwrap: cannot open /proc/sys/user/max_user_namespaces: Read-only file system`). So round 2 writes the pre-reviewed fallback: a `scripts/build.sh` pre-stage (`podman run --privileged` into git-ignored `output/flatpak-repo`, a named volume keeps the SDK), `first-party` takes the repo as a bind mount, `first-party-build` goes: the full recipe is in the ticket comment "image gate result" and the Outcome's step 2. After that the lead measures: sizes, `podman history`, the delta under about 50 MB, CI disk, then RUY-1368 D on a VM. Reviewer non-blocking items are inbox lines to file (second first-party app, NVIDIA GL, CI image disk, reproducible layers, A15.6 text).
  2. (RUY-1640 merged: Opus review CHANGES_REQUESTED on one doc line, fixed by the lead in 702b8a3b with the API review's roms.md notes, Done by override with that reason; full `test` GREEN 2736 on the combined main; inbox RUY-1650. VM steps wait: `romlaunch` restart steps and the image's Flatpak version for A15 k.4.)
  3. (RUY-1634 was merged last: code APPROVE, design no blockers, its two 04 rules committed; inbox RUY-1649. Its full `test` is the push-main run at the end of lead-78: see `git status -sb`; if origin/main is behind, run `scripts\push-main.ps1`.)
- **Dispatch next (ROM Manager path to the console):** RUY-1642 (fixtures off `org.ruyaos.*`; 1640 is merged, so it can start) then **RUY-1644** (flip `installation_for` + imageinst/duplicate-id VM modes; merge only with 1643's first green image), then **RUY-1457** (blocked by 1640 and 1368; adds amendment k.6), then the VM runs (RUY-1638 queue, `romlaunch`/`perms` new steps), then **RUY-1390** (manager door). RUY-1368 is the umbrella (lead work D: bwrap gate, sizes, composefs/SELinux/EROFS, override reach, h.2, `[Instance] extra-args`). Kit-3 (RUY-1406) item 1 is done by 1643; edit that ticket. Other filed: RUY-1639 (frame busy shot, loading cue), 1646 (mock `launch` subcommand), 1647 (chip8 failure rule, proxy-signal check), 1648 (RUY-1630 review notes), 1635 (catalogue with extensions, needs Opus pre-review), 1633, 1632.
- **Worktrees:** `RUY-1611` (1643), `RUY-1454` (1640), `RUY-1634`, `image-0.0.116` (old image checkout, remove when no longer needed), plus two `.claude/worktrees/*` design pads (not mine). RUY-1455 and RUY-1609 were removed. D: about 100 GB free at 17:00.
- **Owner decisions open (unchanged):** upgrade the Paper Plane server to 0.38.0; WSL vhdx off the USB drive (RUY-957); kill old `python3.exe -` stubs and `worktree-done.ps1 -Leftovers -Remove` for RUY-1531 / RUY-1581 (classifier denies the lead).

## Concerns (ranked)
1. The ROM Manager still has no path to the console; the long pole is the image: 1643's gate and first real build, then the VM (composefs read-only, SELinux, override reach).
2. Main has two merges and no full test since 1588: run it (push-main does) before anything else lands.
3. Weekly plan 67 % at 18:50 UTC (limit rule 70 %): one lane at a time after the in-flight ones; 5-hour window 35 %.
4. Gates flake under load (RUY-1637, 1628, 682, 1576); RUY-1605 (batched gate) would make the single test on main routine.
5. Sleep rule not Dell-verified (RUY-1619, 1620). Root `CLAUDE.md` about 10.9 KB (budget 10): prune when touched.

## Process in lead-78
- **Opus pre-reviews found a split in every complex ticket** (1630 into 1630/1640/1641; 1368 into A/B/C + lead D, because nothing built the installation): keep doing it before dispatch; they cost 140-240k tokens each and saved rounds.
- **The lead's WSL run catches what a builder on Windows cannot** (C samples compiled, conformance against the mock, the first podman build): run it before the review, not after.
- **A WSL `ci-samples-linux.sh` run leaves sample payloads in the lane while it runs**: do not run it in a lane where a reviewer tests.
- The 04 rule for a busy primary and its hint (lead-78) is in 04 section 5.6.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-09 (lead-78) | c61fefc3..HEAD | 5 merged (1588, 1641, 1630, 1634, 1640), 1643 in review (CR round 1, gate build running) | 1 blocking (1643 libdir) + 1 lead-found (repo/tmp assert), both fixed; about 12 filed (1639-1648, 1642-1644) | GREEN 2735 (1588), GREEN 2735 + push after 1641/1630/1634, GREEN 2736 after 1640 | none (image not built) |
| 2026-12-09 (lead-77) | 9d91294b..HEAD | 5 merged (1611+1587, 1454, 1455 A r2, 1614 r2), 1 partial (1588) | 2 blocking found by review, both fixed; 11 filed (1630-1638) | GREEN 2735 + 171 app, one run on the combined main | none (image not built) |
