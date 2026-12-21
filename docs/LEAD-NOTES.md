# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes; **`stale-procs.ps1 -Stop` at the start and the handoff**; **4b.8 pace and machine load**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations. Context window 400k: lead-109 started at 26 % (prompt and tools alone) and handed off at about 58 % after 2.5 h. Weekly usage 34 % on 2026-12-21 (resets 12-25 18:00 UTC). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image **0.0.126**, **offline since 2026-12-21 13:40 UTC** (SSH timeout, no ARP entry: ask the owner to power it on).

**OWNER RULES (2026-12-19/20):** the RUY-1931 findings first (deps before them), then the ROM service chain; at least two lanes; Opus builders and Opus reviews for complex tickets; review each ticket against main before dispatch; LEAD.md 4b.8 (keep-awake, one full test at a time, check old agents, test-speed lane); **merge trains**: merge every approved non-overlapping branch, ONE gate per batch, bisect only on red. One image per batch after its merges.

## State after lead-109 (Opus 5.5, 2026-12-21)

- **Merged and pushed:** RUY-1989 + RUY-1978 (host lock: a lock timeout is "NOT RUN" exit 3, killed waiters leave a wait record keyed by worktree+pid, merge-gate/push-main report "not run (lock)", cap 240 min). Gate GREEN, Qt 3247/0, Qt part 334 s. Docs: ADR-048 **A24** (190284a3, RUY-1987) and **ADR-060** (98d47220, RUY-1972 channel).
- **Lanes in flight (builders are subagents of the lead-109 session: keep it open until they finish; their tickets move to In Review with an Outcome when done):**
  - RUY-1968 (VM-check fixtures in WSL), Opus, `D:\dev\RuyaOS-worktrees\RUY-1968`, `t/RUY-1968-vmchecks-wsl`. Overlaps lib-host-lock.ps1 with the merged RUY-1989 (it merges second, resolves). Needs: Opus `ruya-reviewer`.
  - RUY-1986 (shell "Needs your copy"), Sonnet, `...\RUY-1986`, `t/RUY-1986-needs-copy`. Needs: `ruya-reviewer` + `ruya-design-reviewer` (new states, a new GameLinkRow) + `ruya-ux-reviewer` (new page states).
  - RUY-1972 (LaunchFailed, ADR-060), Opus, `...\RUY-1972`, `t/RUY-1972-launch-failed`; services commit 1b18a644, main merged in. Needs: Opus `ruya-reviewer` + `ruya-api-reviewer` (Session1 contract change).
- No image this session (nothing image-relevant merged). VM queue on RUY-1638 unchanged: `vm-library-check.sh romlink` (RUY-1985); rom-door after RUY-1973; RUY-1619 sleep still fails on 0.0.126.

## Decisions in lead-109
- RUY-1986 *denied* = the port's Platform permissions hold a denied `rom.<sha1>` (mirrors roms.rs `probe` :276: a `roms.<system>`/`roms.all` denial does not deny a hash request).
- RUY-1972 split: ruya-session keeps ProtectHome; app-run reads state.json and reports over its notify socket with BARRIER (ADR-060); new Session1 signal `LaunchFailed` before AppExited `launch-failed`. Dell diagnosis split out as RUY-1993 (owner:lead, Ready, Dell offline).
- RUY-1987 Done: A24 (the door waits up to 8 s from identification for the launch record); build = RUY-1994 (Ready, Opus, after RUY-1973). RUY-1973 reviewed + addendum (its rom:<id> case must not arm answer_once), Ready, **after RUY-1968 merges**.
- RUY-1989 criterion 1 amended: the silent exit is made observable by the wait record (suspect 1, the agent tool's kill, ruled out by a 75 min probe).
- Filed RUY-1995 (owner question, lead-109): a change-scoped full test (architect ADR first); the owner asked whether Turkish/theme tests could be skipped: no (only checks of criteria; Qt is 334 s of the run), but a run that touches no shell file could reuse the last green Qt run.

## Next, in order
1. Review the three lanes as their tickets reach In Review; one merge train, one gate (`merge-gate.ps1 -Worktree a,b,c`).
2. RUY-1973 after 1968 merges; then RUY-1994. RUY-1993 when the Dell is back.
3. Speed/health: RUY-1979 (CI lint flakes; 58981507's CI was all green), RUY-1992, RUY-1976, 1974, 1975; time one full run by part (Qt, Rust, VM-check lint, lints) for RUY-1995 and dispatch the architect on it.
4. RUY-1903, RUY-1941 (criteria from A23 first); 1918, 1954, 1960, 1901; mover chain 1930, 1943, 1944.
5. Image after the train (RUY-1985 romlink, 1972 rom-door row after 1973), then Dell update and free-space.ps1.

## Owner topics
- RUY-1953 art source (RUY-1956 asks the architect).
- Lead model: Opus while the board is complex cross-service work; Sonnet for merge/VM/simple stretches (lead-109's answer; the owner has not decided).

## Concerns (ranked)
1. Full tests still all-or-nothing (RUY-1995); the VM-check lint is the long part until RUY-1968/1974/1975 land.
2. The Dell is offline (RUY-1993, the Dell update wait).
3. RUY-1619 sleep freeze reason still wrong on 0.0.126.

## Process in lead-109
- Pre-build reading of three tickets done by the lead itself cost about 20 % context: delegate pre-build reading to a subagent (40-line answer) for all but the shortest tickets.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-21 (lead-108) | 31fd403f..58981507 | train gated + pushed; 1946, 1981, 1985 merged; 1938 split; 1968 reviewed | 2+1 blocking (1946 r1, 1981 r1); 1 overlap fixed before build; 2 filed | train gates GREEN x2 (Qt 3246/0, 3247/0) | 0.0.126 PASS 16/17 (sleep = RUY-1619) |
| 2026-12-21 (lead-109) | 58981507..HEAD | 1989+1978 merged; 1968, 1986, 1972 in flight; 1972 split (ADR-060); 1987 answered (A24) | 1 blocking (1989 r1) fixed in r2; 1 design flaw caught before build (1972 ProtectHome); 4 filed (1993, 1994, 1995, 1972 rewrite) | gate GREEN (Qt 3247/0, Qt 334 s) | not run (Dell offline) |
