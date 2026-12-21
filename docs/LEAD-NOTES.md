# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes; **`stale-procs.ps1 -Stop` at the start and the handoff**; **4b.8 pace and machine load**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations. Context window 400k: lead-110 started at 28 % and handed off at about 58 % after 4 h. Weekly usage 37 % on 2026-12-21 (resets 12-25 18:00 UTC). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image **0.0.126**, back online since 16:05 UTC.

**OWNER RULES (2026-12-19/20):** the RUY-1931 findings first (deps before them), then the ROM service chain; at least two lanes; Opus builders and Opus reviews for complex tickets; review each ticket against main before dispatch (delegate the reading); LEAD.md 4b.8; **merge trains**: merge every approved non-overlapping branch, ONE gate per batch, bisect only on red. One image per batch after its merges.

## State after lead-110 (Opus 5.5, 2026-12-21)

- **Nothing merged.** main = 50500c72 (ADR-061 docs commit) + this handoff; pushed by push-main at the handoff (docs only on top of the 179bda89 green run).
- **Lanes in flight: all are subagents of the lead-110 session (keep it open until they finish; each moves its ticket to In Review with a delta Outcome).** The three lead-109 lanes got round-1 reviews here and are in round 2 with fresh builders:
  - RUY-1968 (VM-check fixtures in WSL; 1067-5084 s -> 163-181 s per lint run), Opus r2, `D:\dev\RuyaOS-worktrees\RUY-1968`, `t/RUY-1968-vmchecks-wsl`; r2 committed 51d73d63 (build wait once per run, revert-check not-run test, podman pattern), full test pending. Needs: delta check by an Opus `ruya-reviewer`.
  - RUY-1972 (LaunchFailed, ADR-060), Opus r2, `...\RUY-1972`, `t/RUY-1972-launch-failed`: r2 = ruya_seqpacket::send_with_fds instead of the hand-written SCM_RIGHTS send; AppExited still sent when the LaunchFailed emit fails; two doc sentences. API review: no blocking. Needs: Opus delta check.
  - RUY-1986 (shell Needs your copy), Sonnet r2, `...\RUY-1986`, `t/RUY-1986-needs-copy`: **scope widened**: AccessPicker's row becomes GameLinkRow (no duplicate row); several count = matchIds; a test for the closing exclusion; absent row elides region/system, keeps size (04 §5.10). Design + UX: no blocking. Needs: delta check (and a design look at the AccessPicker shots).
  - RUY-1976 (flaky tests under load), Sonnet r1, `...\RUY-1976`, `t/RUY-1976-flaky-load`: 88a4ee00, in its final full test. Needs: `ruya-reviewer`.
- Merge order: all four are non-overlapping except 1968's lib-host-lock.ps1/dev.ps1 (1968 merges with them, gate once). One train, one gate (`merge-gate.ps1 -Worktree a,b,c,d`).

## Decisions in lead-110
- ADR-061 (architect, RUY-1995 answered): dev.ps1 test reuses green parts (rust, qt, vmlint) by their inputs; CI stays full. Tickets RUY-1996 (docs-only reuse hole: Rust/VM tests include docs/*.md; Ready, simple), RUY-1997 (part map + lint; Ready, after 1968: both edit dev.ps1), RUY-1998 (reuse, after 1968 and 1997; WSL distro state needs a fingerprint, comment on it), RUY-1999 (re-time after 1975).
- RUY-1903 Ready (normal): A20.3 clarified (lead): a disc-image extension's candidates are systems with a cd block plus those listing it, so a cooked Sega CD .iso stays segacd. RUY-1941 criteria written from A23 (complex, Opus + API review); A23.4 deviation: a two-state hasher picks body/whole at finish; order 1903 -> 1994 -> 1941.
- RUY-1993 Done (Dell): the shell did show "<name> crashed"; 0.0.126's launcher refuses the spike package's old requires.rom shape. RUY-2000 filed (a play_resolve_error tile still playable). The spike packages need rebuilding with the ADR-039 shape before RUY-1939 can be tried on the Dell.
- RUY-1950 closed (fixed in 3e0b29b5). Filed: 2001-2005 (review inbox lines).

## Next, in order
1. Delta reviews of 1968, 1972, 1986 and the 1976 review as they reach In Review; one train, one gate.
2. RUY-1973 after 1968 merges (lead review + A24 addendum on it), then RUY-1994; RUY-1903 (Ready) in parallel; then RUY-1941.
3. Speed: RUY-1996 (now), 1979 + 1992 (one lane, after 1968), 1974 -> 1975, 1997 -> 1998.
4. 1918, 1954, 1960, 1901; mover chain 1930, 1943, 1944.
5. Image after the train (RUY-1985 romlink, rom-door after 1973 with 1972's declined-start row; RUY-1619 sleep), then `scripts/dell-update.sh` and `free-space.ps1`.

## Owner topics
- RUY-1953 art source (RUY-1956 asks the architect).
- Lead model: Opus for complex phases, Sonnet for merge/VM stretches (not decided by the owner).

## Concerns (ranked)
1. Lock queue: four lanes' final runs serialize at ~30 min each (+ VM lint in Git Bash until 1968 merges); reviewers cannot run the full test while lanes hold the lock.
2. Lead-109 builders went quiet with In Progress tickets for hours; their rounds 2 needed fresh builders.
3. RUY-1619 sleep freeze reason still wrong on 0.0.126.

## Process in lead-110
- Pre-build reading and Dell diagnosis delegated to subagents (Opus read 117k, Sonnet Dell 107k): the lead stayed lean until reviews arrived.
- Process: the timing table in `dev.ps1 test`'s summary counts the host-lock wait as run time (3138 s reported, 1903 s of steps): noted on RUY-1995, fix rides on RUY-1998.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-21 (lead-109) | 58981507..d33ec0fc | 1989+1978 merged; 1968, 1986, 1972 in flight | 1 blocking fixed in r2; 1 design flaw caught before build; 4 filed | gate GREEN (Qt 3247/0) | not run (Dell offline) |
| 2026-12-21 (lead-110) | d33ec0fc..HEAD | no merge; 4 lanes reviewed or building; ADR-061; 1903/1941 readied; 1993 Dell done | 6 blocking across 1968, 1972, 1986 r1 (in r2), 1 scope widened; 10 filed (1996-2005) | not run (lanes held the lock) | Dell diagnosis only |
