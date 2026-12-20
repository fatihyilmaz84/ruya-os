# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes; **`stale-procs.ps1 -Stop` at the start and the handoff**; **4b.8 pace and machine load**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations. Context window 400k: lead-107 reached 50 % at about 3 h (screenshots and long fixture logs are the expensive reads). Weekly usage 27 % on 2026-12-20 (resets 12-25 18:00 UTC). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image 0.0.124.

**OWNER RULES (2026-12-19/20):** the RUY-1931 findings first (deps before them), then the ROM service chain; at least two lanes; Opus builders and Opus reviews for complex tickets; review each ticket against main before dispatch; LEAD.md 4b.8 (keep-awake, one full test at a time, check old agents, test-speed lane). One image per batch after its merges.

## State after lead-107 (Opus 5.5, 2026-12-20)

- **OWNER DECISION 2026-12-20 (lead-107): merge trains + tree-reuse gate** (replaces "one merge, one gate"): merge every approved non-overlapping branch, ONE gate per batch, bisect only on red; RUY-1981 (in flight) makes merge-gate reuse a builder's green run when the merged tree equals the tested tree, and builders update their branch from main before the final run. Put RUY-1968 (fixtures in WSL) and the flake tickets (1976, 1979) first in the speed lane.
- **Pushed (94b483fc, gate GREEN, Linux CI job PASSED):** RUY-1962, RUY-1969 (host lock: `dev.ps1 test` queues on `Local\RuyaOS-fulltest`; builders may run full tests, they wait in turn), RUY-1919a (round 2), and two lead fixes: 3e0b29b5 (tst_art_fitted decode deadline, RUY-1950) and 94b483fc (the checks find `lib/vm-wait.sh` via BASH_SOURCE when a fixture sources them; round 2 broke the gate's VM-check lint). Done: 1962, 1969, 1919, 1917, 1888, 1895; RUY-1893 stays open for RUY-1979.
- **Train (first one):** RUY-1939, RUY-1940 and the RUY-1938 design merged as 7ca436fe, a089baa2, 31fd403f under one gate: **the gate was stopped (the owner slept the PC) and has NOT run; main is ahead of origin by the train and this handoff. First: `merge-gate.ps1` on main, then RUY-1939 and RUY-1940 to Done, then `push-main.ps1`.** Their inbox lines are filed (RUY-1982, 1983, 1984); the VM checks are on RUY-1638.
- **Lane stopped:** RUY-1981 (Sonnet builder; stopped by the lead for the PC sleep after it committed 5229ae7e, during its full test; no HANDOFF or Outcome yet): resume a builder with "finish round 1: run the full test, write the Outcome", then ruya-reviewer; `D:\dev\RuyaOS-worktrees\RUY-1981`, `t/RUY-1981-tree-reuse-gate`. Post-build: ruya-reviewer. Worktrees to remove after their merge: RUY-1939, RUY-1940, RUY-1919, RUY-1962 (reused by 1969), RUY-1938-design (`worktree-done.ps1`).
- **Image 0.0.125 still BLOCKED (not touched in lead-107):** make-disk's `cp` inside bootc-image-builder writes the qcow2 to `/output` on 9p (/mnt/d) and failed ENOMEM twice. `.wslconfig` (memory=8GB) is unchanged since 10-27, so it is not a config change. Next step: let make-disk.sh write bib's output to an ext4 folder inside WSL (e.g. /var/tmp/ruyaos-bib/<type>) and move it to output/ afterwards; try it by hand once first (no full test running). Then VM queue (RUY-1638, lead-105's list + 1919a's checks: vm-roms ident/scan/import, vm-platform manage, vm-kit, vm-rom-manager), `dell-update.sh`, Burnout xiso re-import (must land in `xbox`), free-space, remove `...\image-0.0.125`. Build the image from main after 1939 and 1940 merge, so their VM checks ride on it.

## Decisions in lead-107
- RUY-1938: design done (canvas https://claude.ai/artifact/RhBbEcZeWi2wnSUjWdPJ9r, docs/design/library-needs-copy/, 04 §5.10). The Opus pre-build review is its "Lead review before the build" comment: **no `--rom-launch` hint** (A13.4: no launch-argument contract; the root fix is a door-side wait for the launch record, an A15.4 amendment by the architect, own ticket before PW-1b), keep the consent card on one match, split into 1938a (Library1 keys + one `RomRequirement::rank` shared by launcher and library) and 1938b (shell), design corrections listed there. Not Ready: lead-108 splits it and writes the criteria.
- The RUY-1962 gate's red was tst_art_fitted's 3000 ms decode deadline (RUY-1950, fixed); the next red was the ManageResponse flake RUY-1917, which 1919a fixes.

## Next, in order
Review and merge RUY-1981. Build image 0.0.125's successor from main after fixing make-disk (above). Split RUY-1938 (a, b) + architect ticket for the door wait. RUY-1946 (after 1939), RUY-1972 (after 1939; ruya-session accepts only the frozen codes), RUY-1973 (after 1939 and 1919a), RUY-1968 (fixtures in WSL; test-speed lane), RUY-1979 (CI lint flakes, high), then 1974, 1975. RUY-1903 (Mega Drive .bin criteria in its lead-106 comment), then RUY-1941 (criteria from ADR-048 A23 before Ready). Then 1918, 1954, 1960, 1901, mover chain 1930, 1943, 1944.

## Owner topics
- RUY-1953 art source (RUY-1956 asks the architect). RUY-1942 decided (no third-party ports).

## Concerns (ranked)
1. The VM-check lint fixtures take 33-55 min on this host and are the gate's slowest, flakiest part: RUY-1968 (fixtures in WSL) and RUY-1979 are the speed lane.
2. Image 0.0.125 blocked on make-disk ENOMEM (above); the 1919a/1939/1940 VM checks wait for it.

## Process in lead-107
- Reviewers' targeted checks missed a fixture the full gate runs (round 2 of 1919a): a round that moves a shared helper must run the whole `test-vm-checks.sh` (or the gate finds it). Note for ruya-reviewer.md round 2.
- One section of the fixtures: `VMT_ONLY` (RUY-1888), not `VMT_SECTION` (that ran all of them, 55 min).
- Owner: merge trains + tree-reuse gate (above, RUY-1981).

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-20 (lead-106) | f27d249e..7648f5fd | 1962 merged; 1940, 1939, 1919a, 1969 dispatched; 2 architect ADRs | 2 designs fixed before build; 7 filed | builder 1962 RED (flakes); gate not run | 0.0.125 build PASS, make-disk FAIL |
| 2026-12-20 (lead-107) | a3bb5313..HEAD | 1962, 1969, 1919a, 1939, 1940 merged (first train); 1938 designed + reviewed; 1981 dispatched | 2 blocking (1919a r1) fixed in r2; 2 gate reds fixed by lead (1950, vm-wait); 7 filed (1978-1984) | gates RED x3 (2 flakes, the vm-wait bug), then GREEN (Qt 3236/0); train gate not run (PC slept) | not run |
