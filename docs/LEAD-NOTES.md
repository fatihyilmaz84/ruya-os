# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes; **`stale-procs.ps1 -Stop` at the start and the handoff**; **4b.8 pace and machine load**, owner 2026-12-20). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations; `changes` cursor 17968. Context window 400k. Weekly usage 20 % on 2026-12-20 (resets 12-25 18:00 UTC). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image 0.0.124.

**OWNER RULES (2026-12-19/20):** fix the findings, then mature the ROM service; at least two lanes; Opus builders and Opus reviews for complex tickets; review each ticket against main before dispatch. One image per batch after its merges.

**OWNER PRIORITY (2026-12-20 14:00): the RUY-1931 findings come first, before the ROM chain; anything they depend on goes before them.** Order (Paper Plane sort_order, all urgent): **RUY-1940** (ROM card behind the launch splash: the first start deadlocks 600 s; a port exiting before its window gives no reason; a launch-flow change: design + Opus pre-build review) -> **RUY-1939** (ruya-play-launch resolves requires.rom, `${rom}` fd placeholder; A15 launch record; contract: Opus) -> **RUY-1962** (PlayTrust qsTr) -> **RUY-1938** (Library "Needs your copy" + port <-> ROM link; new state and copy: design first) -> **RUY-1946** (hello-recomp sample + how-to; after 1939) -> **RUY-1941** (headered .smc, megadrive .bin). Blocks are set in Paper Plane (1939 -> 1946). All are Backlog: review each against main and make it Ready; parallel lanes where files do not overlap (1940 shell, 1939 services). **Beside them (owner): RUY-1919** (ADR-058 FIFO fake servers, a scripts lane) and the speed-ups **RUY-1968** (VM-check fixtures in the Fedora WSL via dev.ps1; owner allowed it; same runner as 1919: one after the other), **RUY-1969** (host lock: one full test at a time), **RUY-1970** (lead: keep-awake; now in LEAD.md 4b.8, close it once checked). Then RUY-1918, 1954 and the rest of the ROM chain.

## State after lead-105 (Opus 5.5, 2026-12-20)

- **Pushed 1dbafb47** (push-main full test green, Qt 3235/0, the split VM-check sections passed): RUY-1928, 1871, 1936, 1937, 1949 merged and **Done**; their worktrees removed. A21.7 committed; RUY-1918 split (RUY-1960).
- **Local main, not pushed:** RUY-1900 merged (approved by the Opus reviewer; follow-ups RUY-1971) plus LEAD.md 4b.8 and this file. Run `push-main.ps1` first thing (full test), then move RUY-1900 to Done and remove `D:\dev\RuyaOS-worktrees\RUY-1900` with worktree-done.ps1. No lane is in flight.
- **Image next (1900 + 1949 are in):** 0.0.125 (`image-chain.sh 0.0.125 oci`, detached worktree), VM queue on RUY-1638 (its lead-105 comment lists the checks: kit check, roms scan boot-tree stick, roms signature with PS1/PS2, play rom-door + platform chip8), `dell-update.sh`, re-import the owner's Burnout xiso (must land in `xbox`).
- **Ready, reviewed:** RUY-1918 (A21 part a), RUY-1954 (CoverCard), RUY-1919. Then RUY-1960 (A21 part b), RUY-1901, 1903, mover chain 1930, 1943, 1944.
- **Old design worktrees** under `.claude/worktrees/design-*` (5): check each is merged, then remove (`worktree-done.ps1`).

## Owner topics
- RUY-1953 art source (owner's direction: ruyaos.org art catalog first; RUY-1956 asks the architect; hosting publisher art is the owner's rights call). RUY-1942 decided (no third-party ports).
- Close the old lead-104 session "ROM service maturity" (idle; its builder came back after the PC's sleep and amended a commit in a worktree another builder used).

## Concerns (ranked)
1. Test time dominates every ticket (a full test 40-85 min, paid 3-4 times): RUY-1919, 1968, 1969 and LEAD.md 4b.8.
2. RUY-1940 and RUY-1938 need designs before builders (a new flow, a new Library state).

## Process in lead-105
- Process: LEAD.md 4b.8 (owner: every lead works this way): keep-awake, one full test at a time, check old agents before re-dispatch, wait on a script's process or log (never a marker written after it), a test-speed lane beside product lanes. Tickets RUY-1968, 1969, 1970.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-20 (lead-104) | 544d3254..dda7feee | 1772, 1716, 1927 merged; 1951 design | 0 blocking; 11 filed | gate 1772 RED (VM lint hangs only; Qt 3233/0) | none |
| 2026-12-20 (lead-105) | dda7feee..HEAD | 1928, 1871, 1936, 1937, 1949, 1900 merged; A21.7; 1918 split (1960) | 4 blocking fixed (1936 journal, 1871 XML, 1949 stop_app, 1937 doc); 14 filed (1958-1971) | gate 1928+1871 RED (hangs); push 1dbafb47 GREEN (Qt 3235/0) | 1936: kit check PASS on 0.0.124 |
