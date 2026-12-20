# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes; **`stale-procs.ps1 -Stop` at the start and the handoff**; **4b.8 pace and machine load**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations; `changes` cursor 18088. Context window 400k. Weekly usage 25 % on 2026-12-20 (resets 12-25 18:00 UTC). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image 0.0.124.

**OWNER RULES (2026-12-19/20):** the RUY-1931 findings first (deps before them), then the ROM service chain; at least two lanes; Opus builders and Opus reviews for complex tickets; review each ticket against main before dispatch; LEAD.md 4b.8 (keep-awake, one full test at a time, check old agents, test-speed lane). One image per batch after its merges.

## State after lead-106 (Opus 5.5, 2026-12-20)

- **Unpushed on main:** d4411c48 (merge RUY-1962, approved; **its merge gate has not run**) and 7648f5fd (docs: ADR-058 transport amendment and ADR-048 A23, both Accepted (architect, 2026-12-20), verbatim). Lead-106 handed off at 60 % context while two lanes ran full tests, so it did not gate or push (4b.8). **First:** when no full test runs, `merge-gate.ps1` on main (full test), then RUY-1962 to Done, then `push-main.ps1`.
- **Lanes in flight (Opus builders were this session's subagents: their HANDOFFs will not reach you; read the ticket state, Outcome comment and branch):**
  - RUY-1940 (shell, ROM card over the launch splash) `D:\dev\RuyaOS-worktrees\RUY-1940`, `t/RUY-1940-rom-card-over-splash`, commit c30d0bca. Post-build: ruya-reviewer (Opus) + design reviewer.
  - RUY-1939 (services, the .play launcher is the ROM door client, `${rom}`, launch_failed codes) `...\RUY-1939`, `t/RUY-1939-launcher-rom-door`, 31e36d56. Post-build: ruya-reviewer (Opus) + ruya-api-reviewer (public format).
  - RUY-1919 part a (scripts, event waits + short-wait lint; fixes CI lint red) `...\RUY-1919`, `t/RUY-1919-vmcheck-event-waits`, a8b14741. Post-build: ruya-reviewer (Opus); after the push check `gh run list -L 3`.
  - RUY-1969 (scripts, full-test named-mutex lock; Sonnet) in the reused worktree **`...\RUY-1962`**, `t/RUY-1969-fulltest-lock`, 570a5580. Post-build: ruya-reviewer.
  If a ticket is still In Progress with no new commit for over an hour, check ListAgents and this session before re-dispatching (4b.8).
- **Image 0.0.125:** the build PASSED (119 min; podman storage in WSL has it) but make-disk FAILED: `cp: ... disk.qcow2: Cannot allocate memory` (make-disk beside full tests, dev-setup.md). Redo when no full test runs: `wsl -d FedoraLinux-44 -- bash -lc 'cd /mnt/d/dev/RuyaOS-worktrees/image-0.0.125 && SKIP_BUILD=1 scripts/image-chain.sh 0.0.125 oci'` (detached worktree at f27d249e; it lacks the lead-106 merges, which need no VM check). Then the VM queue on RUY-1638 (its lead-105 comment lists the checks), `dell-update.sh 0.0.125`, re-import the owner's Burnout xiso (must land in `xbox`), `free-space.ps1`, remove the image worktree.

## Decisions and splits in lead-106
- RUY-1939: the launcher is the door client inside the app's sandbox (ADR-039 amendment 2, Accepted (lead); the builder writes the text). Split off: RUY-1972 (AppExited carries the launch_failed reason; ruya-session + Session1 + shell; after 1939), RUY-1973 (vm-play-check rom-door with `${rom}`; after 1939 and 1919), `--rom-launch` hint to RUY-1938.
- RUY-1940 part (2) is RUY-1972 (incl. a Dell repro of "no sentence at all").
- RUY-1919 split: part a in flight; RUY-1974 (fake server, roms-fake) and RUY-1975 (door-fake) follow the ADR-058 amendment (127.0.0.1 TCP via bash /dev/tcp, Linux only) **after RUY-1968**. So the order is 1919a -> 1968 -> 1974 -> 1975 (a change to the owner's "1968 after 1919": the FIFO design cannot run on this host).
- RUY-1941: SNES copier header = ADR-048 A23 (Accepted, committed); the Mega Drive `.bin` half folded into RUY-1903 (comment has the criteria). 1941 needs its final criteria written from A23 (its lead-106 comments have the doc text); after RUY-1903. RUY-1977 inbox (other headers, .smd).
- RUY-1962 approved and merged; RUY-1970 Done; RUY-1976 inbox (load flakes, relates 1950).

## Next, in order
RUY-1938 (design first; carries the `--rom-launch` hint), RUY-1946 (after 1939), RUY-1972, RUY-1973, RUY-1968 (after 1919a), RUY-1903 then RUY-1941, RUY-1918, RUY-1954, RUY-1960, RUY-1901, mover chain 1930, 1943, 1944.

## Owner topics
- RUY-1953 art source (owner's direction: ruyaos.org art catalog first; RUY-1956 asks the architect; hosting publisher art is the owner's rights call). RUY-1942 decided (no third-party ports).

## Concerns (ranked)
1. Test load: builders still ran full tests side by side (RUY-1962 saw a 3-wide run); RUY-1969's lock fixes it once merged.
2. Image builds collide with full tests (make-disk out of memory); run the chain's make-disk only when no full test runs.

## Process in lead-106
- Opus pre-build reviews ran in parallel (4 tickets in about 3 min each) and found two designs that could not work as written (ADR-058 FIFO, A23's member field); a focused architect run answered both. `worktree-done.ps1` refuses `.claude\worktrees\*` (design worktrees): removed with `git worktree remove` after checking them merged.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-20 (lead-105) | dda7feee..a13772f5 | 1928, 1871, 1936, 1937, 1949, 1900 merged | 4 blocking fixed; 14 filed | push 1dbafb47 GREEN (Qt 3235/0) | kit check PASS on 0.0.124 |
| 2026-12-20 (lead-106) | f27d249e..HEAD | 1962 merged; 1940, 1939, 1919a, 1969 dispatched; 2 architect ADRs | 2 designs fixed before build (ADR-058, A23); 7 filed (1972-1977) | builder 1962 RED (2 load flakes, green alone); gate not run | 0.0.125 build PASS, make-disk FAIL (memory) |
