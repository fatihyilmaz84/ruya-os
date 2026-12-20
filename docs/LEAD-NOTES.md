# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes; **`stale-procs.ps1 -Stop` at the start and the handoff**, owner 2026-12-20). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations; `changes` cursor 17968. Context window 400k. Weekly usage 19 % on 2026-12-20 (resets 12-25 18:00 UTC). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image 0.0.124.

**OWNER RULES (2026-12-19/20):** fix the findings, then mature the ROM service; at least two lanes; Opus builders and Opus reviews for complex tickets; review each ticket against main before dispatch. One image per batch after its merges.

**OWNER PRIORITY (2026-12-20 14:00): the RUY-1931 findings come first, before the ROM chain; anything they depend on goes before them.** Order (Paper Plane sort_order, all urgent): RUY-1949 (gates) -> push main with RUY-1937 -> **RUY-1940** (ROM card behind the launch splash: the first start deadlocks 600 s; a port exiting before its window gives no reason; a launch-flow change: design + Opus pre-build review) -> **RUY-1939** (ruya-play-launch resolves requires.rom, `${rom}` fd placeholder; A15 launch record; contract: Opus) -> **RUY-1962** (PlayTrust qsTr) -> **RUY-1938** (Library "Needs your copy" + port <-> ROM link; new state and copy: design first) -> **RUY-1946** (hello-recomp sample + how-to; after 1939) -> **RUY-1941** (headered .smc, megadrive .bin; first in the serial mover chain). Blocks are set in Paper Plane (1937 -> 1939/1938/1946/1962, 1939 -> 1946). All are Backlog: review each against main and make it Ready; run them in parallel lanes where files do not overlap (1940 shell, 1939 services). **Owner, 2026-12-20: RUY-1919 (ADR-058 FIFO fake servers: the VM-check fixtures' per-case cost) runs in parallel with 1940/1939 as its own scripts lane, after RUY-1949 merges.** Then RUY-1918, 1954 and the rest of the ROM chain.

## State after lead-105 (Opus 5.5, 2026-12-20, handed off at 59 % context)

- **Pushed** dda7feee at 09:36 (full test green, Linux CI job PASSED). Worktrees RUY-1772 and RUY-1927 removed.
- **Local main NOT pushed** (HEAD = this commit): merges RUY-1928 (98e5dec7), RUY-1871 (e02d55b6, with the lead's round-2 1a3af8e3), A21.7 (17a98def), RUY-1936 (ef585bee). All three approved (1871 round 2 approved by the lead: XML comment + Outcome only). **Merge gate of 1928+1871 RED only in the VM check lint**: roms-drive, platform-romlaunch, platform-sandbox, image-installation killed at 1800 s while 3 lanes ran (5084 s; Qt 3235/0, Rust and every other lint green). Not reverted. The three tickets stay In Review; **Done once a full test of main is green**: run `push-main.ps1` when at most one lane builds (or after RUY-1949 merges). Remove worktrees RUY-1871, RUY-1928, RUY-1936 with `worktree-done.ps1` after that.
- **RUY-1937 merged too** (82b561ac; reviewer + API reviewer approved; lead doc fix): In Review until main's full test is green, like 1928/1871/1936. Worktree `...\RUY-1937` to remove after.
- **Lanes in flight (agents of lead-105; their HANDOFFs come back to that session, which ended at 59 % context: treat as stalled builders, LEAD.md 4b.4, but first check with ListAgents that the agent is really gone):**
  - RUY-1949 (VM-check hangs, Opus; absorbs 1697, 1832) `...\RUY-1949`: commit 07f13a56 (split the slow sections, bound stop_app). **HANDOFF done** (full test green, 69 sections in 1605 s, green marker); Opus `ruya-reviewer` dispatched by lead-105 at handoff: read its verdict on the ticket. Merge it first: it un-reds every gate. Then `push-main.ps1` with no other lane in its full test.
  - RUY-1900 (PS1/PS2/PSP by ISO9660, A19, Opus) `...\RUY-1900`, dispatched ~12:20; commit 00e74cb1 so far; review with Opus `ruya-reviewer`. **Since RUY-1871 a loose PS1/PS2 .iso/.bin/.img without a cue is "not a game"; no image goes to the Dell before RUY-1900 merges.**
- **Ready, reviewed:** RUY-1918 (A21 part a, Opus; split this session, after A21.7), RUY-1954 (CoverCard, Sonnet high; design + UX reviewers). Then RUY-1960 (A21 part b, contract, after 1918), RUY-1901, 1903, mover follow-ups 1930, 1943, 1944, 1941 (serial).
- **Image:** after 1900 + 1949 merge: 0.0.125 (`image-chain.sh 0.0.125 oci`, detached worktree), VM queue on RUY-1638 (adds `vm-roms-check.sh signature` + scan boot-tree stick, `vm-kit-check.sh check`), `dell-update.sh`, re-import the owner's Burnout xiso (must land in `xbox`).
- **Old design worktrees** under `.claude/worktrees/design-*` (5): check each is merged, then remove (`worktree-done.ps1`).

## Owner topics
- RUY-1953 art source (owner's direction: ruyaos.org art catalog first; RUY-1956 asks the architect; hosting publisher art is the owner's rights call). RUY-1942 decided (no third-party ports).
- The earlier lead session "ROM service maturity" (lead-104) is still open and idle; its builder on RUY-1936 was alive after the sleep and amended a commit in the worktree (the lead reworded it). Close old lead sessions before a new one runs.

## Concerns (ranked)
1. Gates go red under lane load (RUY-1949). Push and gates with at most one lane building until it merges.
2. A builder "dead after sleep" may be alive: check `ListAgents` and the old session before re-dispatching a round into its worktree.
3. My background wrappers wrote no `.done` marker (`exit` in push-main/merge-gate ends the host first): wait on the script's process or read its log instead.

## Process in lead-105
- Process: none in scripts; concern 2 and 3 recorded here.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-20 (lead-104) | 544d3254..dda7feee | 1772, 1716, 1927 merged; 1951 design | 0 blocking; 11 filed | gate 1772 RED (VM lint hangs only; Qt 3233/0) | none |
| 2026-12-20 (lead-105) | dda7feee..HEAD | 1928, 1871, 1936, 1937 merged; A21.7; 1918 split (1960) | 2 blocking fixed (1936 stale journal, 1871 XML); 4 filed (1958-1961) | push GREEN; gate 1928+1871 RED (VM lint hangs only; Qt 3235/0) | 1936: vm-kit-check PASS on 0.0.124 |
