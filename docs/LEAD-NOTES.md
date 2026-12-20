# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes; **`stale-procs.ps1 -Stop` at the start and the handoff**, owner 2026-12-20). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations. Context window 400k. Weekly usage 14 % on 2026-12-20 (resets 12-25 18:00 UTC). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image 0.0.124; it keeps the RUY-1931 spike apps and developer mode.

**OWNER RULES (2026-12-19):** fix the findings, then mature the ROM service; at least two lanes; Opus builders and Opus reviews for complex tickets; review each ticket against main before dispatch. One image per batch after its merges.

## State after lead-104 (Opus 5.5, 2026-12-20, handed off at 60 % context)

- **NOT PUSHED.** origin/main = 544d3254. Local main has: RUY-1772+1716 merge, RUY-1951 design (two merges), RUY-1927 merge, and this handoff commit (stale-procs.ps1, LEAD.md rule).
- **RUY-1772 merge gate RED only in the VM check lint:** sections roms-drive, platform-sandbox, image-installation hung to 1800 s under 4-lane load (Qt Quick 3233/0, Rust green; the branch touched no VM script). A re-run of the three sections with `VMT_SECTION=<name> bash scripts/test-vm-checks.sh` was NOT a valid isolation (each run printed the same other sections and was still going after 30 min; stopped): `VMT_SECTION` is the runner's internal per-job switch, not a filter. **First thing:** with no lane building, run `push-main.ps1` (it runs the full test). Green -> pushed. Red for a real reason -> revert the RUY-1772 merge and reopen 1772/1716. RUY-1927 (Done, approved) is merged on top and rides on the same push gate.
- **The owner put the PC to sleep at about 01:35 (2026-12-20)** with the three lanes below committed and clean (1936: 1 commit, 1871: 1, 1928: 2), most likely in their final `dev.ps1 test`; their agents and runs died with the sleep. Treat each as a stalled builder (LEAD.md 4b.4): read the ticket's handoff/Outcome if any, then send the branch to the reviewer with "verify everything yourself", or resume a builder on it if the work is unfinished.
- **In flight (builders were dispatched by lead-104; their HANDOFFs return to that session; if it is gone, read the tickets' handoff comments and worktrees):**
  - RUY-1936 (kit pad1, Opus, VM + Dell rights) `D:\dev\RuyaOS-worktrees\RUY-1936`.
  - RUY-1871 (ROM allowlist A20a, Opus) `...\RUY-1871`, had a commit b2eba951. Needs an Opus `ruya-reviewer`.
  - RUY-1928 (Play no-app/unavailable, Sonnet, public API) `...\RUY-1928`: **HANDOFF done** (tip da939470; Qt 3235/0, Rust and app tests green; full test red only from the same three VM-check hangs; no green marker, so the merge gate runs the full test). Needs `ruya-reviewer` plus `ruya-api-reviewer` (possibly public: Play's ManageResponse may be `no-app`/`unavailable`, experimental, documented). Inbox filed: RUY-1957 (VM coverage of no-app).
  - Worktrees `...\RUY-1772` and `...\RUY-1927` are merged: remove with `worktree-done.ps1` after the push gate.
- **Ready next (reviewed before the build this session):** RUY-1937 (ROM-door ports: requires.rom + the Platform1 talk grant, ADR-039 amendment; Opus pre-build review done, split into 1937 / 1938 / 1946; Opus builder). ROM chain after RUY-1871 merges: RUY-1918 -> 1900 -> 1901, 1903; then RUY-1930, 1943, 1944, 1941 (same mover/systems files: serial).
- **Filed:** RUY-1946 (hello-recomp sample + how-to), 1947 (high: forget an app's ROM choices on removal), 1948 (Store refuses `play.*`), 1949 (high: VM-check sections hang under load; relates 1832, 1697, 1839), 1950 (tst_art_fitted 3 s picture waits), 1952 (libretro Snaps/Titles as ROM heroes), 1953 (owner-decision: art source), 1954 (build the CoverCard), 1956 (architect: ruyaos.org art catalog).
- **Stale processes:** two `python3 -` spinners (PIDs 131300, 249996, 1-2 days at 100 % CPU) and three 77 h shells stopped (owner approved and made it a rule); RUY-1839 can close once the next lead checks nothing returns.

## Owner topics this session
- **Art (RUY-1951 Done):** canvas https://claude.ai/artifact/Xr55v5t5q4yu1ovhjbzAyn, export `docs/design/cover-card/`, 04 section 5.9. **Owner decided: Always fill** (every cover fills its 2:3 card, centre crop, no ground; US SNES/N64 keep 46 %), merged as 04 section 5.9. RUY-1954 (build) is ready to plan.
- **Art source (RUY-1953):** terms read (IGDB/Twitch forbids re-distribution and storage beyond a 24 h cache; SteamGridDB personal non-commercial, no distribution; ScreenScraper per-user accounts, free software only, hash matching). Owner said "not yet" to the ScreenScraper recommendation, then gave the direction: **a ruyaos.org art catalog first** (keyed by sha1, IGDB id, Steam appid...), other sources as fallback; options (e) logo role and (f) LaunchBox/ES-DE folder import added. RUY-1956 asks the architect for the design; the rights question (publisher art on our server) is the owner's.

## Concerns (ranked)
1. Lanes + full `dev.ps1 test` overload the machine: VM-check sections hang at 1800 s (RUY-1949). Run gates and push-main with at most two lanes building.
2. The harness denied a builder's `git commit` twice before (RUY-1809); not seen this session.
3. vm-kit-check pad1 (RUY-1936 in flight).

## Process in lead-104
- Process: `scripts/stale-procs.ps1` + LEAD.md step 1 (owner rule: stop what Claude sessions left behind).

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-19 (lead-103) | 756cdcc0..544d3254 | 1809, 1912, 1899 merged; 1931 spike Done; A22 | 0 blocking; 3 spec gaps fixed; 20 filed | gate 1809 GREEN 3192/0 | 0.0.124: 11 PASS / 1 FAIL (kit pad1) |
| 2026-12-20 (lead-104) | 544d3254..HEAD | 1772, 1716, 1927 merged; 1951 design | 0 blocking; 11 filed | gate 1772 RED (VM lint hangs only; Qt 3233/0) | none |
