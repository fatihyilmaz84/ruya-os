# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes; **`stale-procs.ps1 -Stop` at the start and the handoff**; **4b.8 pace and machine load**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations. Context window 400k: lead-111 started at 26 % and handed off at about 60 %. Weekly usage 39 % on 2026-12-21 (resets 12-25 18:00 UTC). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image **0.0.126**.

**OWNER RULES (2026-12-19/20/21):** the RUY-1931 findings first (deps before them), then the ROM service chain; **and now the Home redesign (owner 2026-12-21: start with RUY-1879, RUY-1880)**; at least two lanes; Opus builders and Opus reviews for complex tickets; review each ticket against main before dispatch (delegate the reading); LEAD.md 4b.8; merge trains, ONE gate per batch; one image per batch after its merges. **New: the fold-in rule (owner 2026-12-21, CLAUDE.md step 4):** builders fix small follow-ups in files they already change (`folded:` in the HANDOFF); the lead batches small inbox tickets into the next lane in the same files.

## State after lead-111 (Opus 5.5, 2026-12-21)

- **Merged on main (train 1):** RUY-1968 (13847117), RUY-1986, the fold-in rule, RUY-1972 (20157c2d; `.ts` conflict merged with lconvert in Git Bash: PowerShell 5.1 mangles Turkish when piping `git show`). All Done. The ONE gate (`output\gate-train1.log`, worktrees 1968,1986,1972) was queued for the lock at handoff; this handoff merges after it. **If the gate was red or NOT RUN when you read this: re-run `merge-gate.ps1 -Worktree <the three>`, bisect on red.** Then remove those three worktrees (`worktree-done.ps1`).
- **Approved, not merged:** RUY-1903 (`...\RUY-1903`, `t/RUY-1903-disc-precedence`, a8a3706d; full test green): merge first in the next train (before RUY-1941). RUY-1996 (`...\RUY-1996`, `t/RUY-1996-docs-reuse`, 802890a7; full test green; r2 APPROVE; before RUY-1997).
- **Lanes building (subagents of the lead-111 session; keep it open until they report):**
  - RUY-1973 (vm-play-check rom-door), Sonnet, `...\RUY-1973`, `t/RUY-1973-rom-door-vm`, last 067ffef9. Needs: HANDOFF then review.
  - RUY-1880 (Home: `added`), Sonnet, `...\RUY-1880`, `t/RUY-1880-library-added`. Needs: HANDOFF then review.
- **Ready, waiting for a lane:** RUY-1879 (Home model, complex, Opus builder + Opus review) AFTER 1880 merges; RUY-1992 + RUY-1979 as one lane, worktree `...\RUY-1992` (`t/RUY-1992-vm-waits`, from 20157c2d, not dispatched), fold RUY-2007 and RUY-2008 into it; RUY-1997 (Opus) after 1996, then 1998.

## Decisions in lead-111
- RUY-1903: A20.3 is precedence (a held disc block drops the file-block matches), not a narrower candidate set (lead-110's rule could never sign `.bin`).
- RUY-1880: `added` = one first-seen store in ruya-library for every source, per-source baselines; choices.rs's atomic store lifted into a shared helper. RUY-1879: contract shape copied from Get/SetRunnerChoice; "deleted profile loses it" moved out (RUY-971).
- RUY-1997 replaces RUY-1996's run-time grep with test-parts.json (one scanner).

## Next, in order
1. Gate result -> push (`push-main.ps1`); merge 1903 + 1996 (+1973 when approved) as train 2 (both full tests green: the gate may reuse), one gate.
2. Reviews of 1973, 1880 as they hand off; then dispatch 1879 (Opus) and 1994 (after 1973); 1992+1979 lane; 1997.
3. RUY-1941 after 1903 and 1994 (Opus + API review).
4. Image after train 2: VM queue (RUY-1638): vm-roms-check signature+scan (1903), vm-library-check romlink (1985), vm-play-check rom-door (1973, with 1972's LaunchFailed row), vm-library-check added (1880); RUY-1619 sleep. Then `dell-update.sh`, `free-space.ps1`.
5. 1918, 1954, 1960, 1901; mover chain 1930, 1943, 1944; Home 1881-1883 after 1879.

**Design sessions the owner wants started by the next lead (owner 2026-12-21):** RUY-2017 Ruya Hub redesign with tabs like the Xbox Series guide, no Volume slider (the TV does volume); RUY-2018 performance overlay redesign; RUY-2019 Downloads redesign; RUY-2020 Notifications page redesign. **RUY-2017 owns the navigation map** to all four (tab or page, every way in, focus, Back; owner: "the navigation to these items should also be considered"): design them in one session, or start the others from 2017's map. Canvas first (LEAD.md 5), exports to `docs/design/`, then builder tickets. **Every design session first reads RUY-2021** (what to learn from RecompLauncher, GPL-3.0: ideas only, in our design language; owner: "don't take things over just to copy"); the owner approved all ideas (2026-12-21): tickets RUY-2022 exit codes and RUY-2023 dump labels (public format: Opus pre-build review fixes the ADR-060/039 amendment shape, API review), 2024 disc slot, 2025 multi-file setup design, 2026 dev checklist, 2027 system table; the rest are criteria on 2017, 2019, 1881.

## Owner topics
- RUY-1953 art source (RUY-1956 asks the architect). Lead model not decided.

## Concerns (ranked)
1. **The full-test lock is not FIFO (RUY-2011, high):** RUY-1972 waited 112 min, the train gate 30+ min behind later arrivals. It is now the bottleneck: build RUY-2011 early.
2. RUY-2010 (high): GameLinkRow's elide test cannot fail, and a narrowed absent row put the size under the badge in lead-111's try: maybe a real layout bug.
3. Root `CLAUDE.md` is 11.6 KB (budget ~10 KB): prune it (3b).
4. RUY-1619 sleep freeze reason still wrong on 0.0.126.

## Process in lead-111
- Process: the fold-in rule (CLAUDE.md, ruya-builder/reviewer, LEAD.md 4b.6). A stopped gate that had tested nothing is cheaper than a second gate: lead-111 stopped the 1968-only gate and ran one for the train.
- Lead mistake: tried to fix RUY-1986's weak test by hand (3 runs, ~15k tokens) then filed it anyway: hand such fixes to a builder at once. A revert check by Copy-Item keeps the old mtime, so the build skips it: touch the file.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-21 (lead-110) | d33ec0fc..b1e14284 | 1976 merged; 3 lanes in round 2; ADR-061; 1903/1941 readied | 6 blocking (in r2); 11 filed | 1976 gate GREEN (reuse) | Dell diagnosis only |
| 2026-12-21 (lead-111) | b1e14284..HEAD | 1968, 1986, 1972 merged; 1903 approved; 1996, 1973, 1880 building; Home started | 1 blocking (1996, r2); 2 pre-build reshapes (1903 rule, 1879 AC); 7 filed (2007-2011, 2016; 3 dups archived) | train gate: see log | none (no image) |
