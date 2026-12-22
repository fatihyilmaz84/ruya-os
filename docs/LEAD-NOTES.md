# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes; **`stale-procs.ps1 -Stop` at the start and the handoff**; **4b.8 pace and machine load**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations. Context window 400k: a lead starts at about 26 % and hands off at 60 %. The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image **0.0.126**.

**OWNER, 2026-12-22 00:30 (asleep, back in the morning):** keep building without a stop, usage does not matter; **no new image yet**; keep the PC awake and the session alive; focus on the ROM work (important tickets) and **the new Home**; when the context is full start a new lead session (`start_session`), else go on. Ask nothing; collect questions for the morning report.
**Standing rules (2026-12-19/20/21):** RUY-1931 findings first (deps before them), then the ROM service chain, and the Home redesign; Opus builders and reviews for complex tickets; review each ticket against main before dispatch (delegate the reading); merge trains, ONE gate per batch (call `merge-gate.ps1` from PowerShell itself, not `powershell -File`); the fold-in rule.

## State after lead-112 (Opus 5.6, 2026-12-22)

- **On main, NOT pushed:** 1903, 1996 (train 2), the approved designs (Hub tabs, Home with 2:3 covers, performance overlay; owner: "Approve both", "Approve as drawn"), `CLAUDE.md` pruned. The ONE gate for all of it was started at the handoff by lead-112, which relays its result. **Edit or commit nothing on main until it ends.** Green: move 1903 and 1996 to Done, `push-main.ps1`, remove their worktrees (`worktree-done.ps1`).
- **Lanes** (worktrees `D:\dev\RuyaOS-worktrees\RUY-n`). Review only after the builder's HANDOFF, never on the green marker alone (lead-112 did, while the builder still committed).

| Lane | Branch | State | Runs in |
|---|---|---|---|
| RUY-1880 (`added`) | t/RUY-1880-library-added, 4ed918c7 | round 2 done, test green; delta review running | builder: lead-111 session; reviewer: lead-112 |
| RUY-1973 (rom-door VM) | t/RUY-1973-rom-door-vm | round 2 building | lead-111 session |
| RUY-2011 (FIFO lock) | t/RUY-2011-lock-fifo, 40116b38 | round 1, final test queued | lead-112 |
| RUY-1992 + 1979 (folds 2007, 2008) | t/RUY-1992-vm-waits | round 1 | lead-112 |
| RUY-1997 (test-parts map) | t/RUY-1997-test-parts | round 1, Opus | lead-112 |
| RUY-1941 (.smc header) | t/RUY-1941-smc-header | round 1, Opus; then code AND API review | lead-112 |
| RUY-1954 (CoverCard) | t/RUY-1954-cover-card | round 1, Opus; then code and design review | lead-112 |

- The lead-111 session ("Lead session round 2") and the lead-112 session only relay: HANDOFFs and verdicts come from them; send round 2 texts to them for their builders.

## Next, in order
1. Reviews as HANDOFFs land; **merge RUY-2011 first when approved** (the queue is the bottleneck), then every lane merges main.
2. **Home:** 1954 -> 1881 part 1 (column, compact hero, focus) -> 1879 (Opus; after 1880 merges; reviewed) -> 1881 part 2 -> 1882 (split: menus, then reorder mode) -> 1883. RUY-2041 (dim and "more" mark) may run beside 1881 part 1 if it leaves Home's rows in Shell.qml alone. Reviews and rulings are on 1954 and 1881.
3. **ROM:** 1994 (Opus; after 1973 and 1941: order swapped by lead-112), then 1918, 1960, 1901; mover chain 1930, 1943, 1944. 1938 is Blocked: check whether its blocker still holds.
4. 1998 after 1997 and 2011; 2010 (GameLinkRow elide) in the next shell lane.
5. Hub tabs 2030 to 2038 and overlay 2043 to 2045 are unblocked, after Home: each needs a lead review (Opus for 2033); 2047 (font digits) before the overlay. Open design tickets: 2019 Downloads, 2020 Notifications (follow 2017's map; may be mostly settled by the Hub design: check first). RecompLauncher: 2022, 2023 (public format), 2024 to 2027.
6. **When the owner allows an image:** VM queue (RUY-1638): vm-roms-check signature+scan (1903), vm-library-check romlink (1985) and added (1880), vm-play-check rom-door (1973); RUY-1619 sleep still fails on 0.0.126. Then `dell-update.sh`, `free-space.ps1`.

## Questions for the owner (morning report)
- Home at a large UI size or overscan: a cover row does not fit under the hero, so there (only there) the hero fades while the focus is in the rows. Lead's choice; the default size keeps "no shrinking".
- "See all" tile on Home rows (needs a drawing)? A cap on Pinned (the approved canvas has none)? 2:3 on the Apps page too?
- RUY-1953 art source. Lead model not decided.

## Concerns (ranked)
1. Seven lanes wait for one full-test lock (30 to 45 min each) until 2011 and 1998 land. Do not add lanes that need a full test soon.
2. D: 67 GB free with three Rust lanes growing: check before each new worktree (4b.2).
3. RUY-2010: maybe a real layout bug. Root `CLAUDE.md` is 11.0 KB (budget about 10).

## Process in lead-112
- Another lead session may show in `ListAgents` at the start: it is the old lead relaying (its transcript's message count shows it). A gate that only waits for the lock can be stopped at no cost to add merges to its batch.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-21 (lead-111) | b1e14284..HEAD | 1968, 1986, 1972 merged; 1903 approved; 1996, 1973, 1880 building; Home started | 1 blocking (1996, r2); 2 pre-build reshapes (1903 rule, 1879 AC); 7 filed (2007-2011, 2016; 3 dups archived) | train gate GREEN (Qt 3280/0) | none (no image) |
| 2026-12-22 (lead-112) | edfa5187..HEAD | 1903, 1996 and the Hub, Home 2:3 and overlay designs merged; 2011, 1992+1979, 1997, 1941, 1954 building; 1880, 1973 in round 2 | 6 blocking (2 on 1880, 4 on 1973: its fake chip8 printed lines the real one never prints); 2 filed (2046, 2047) | train 2 gate queued at the handoff | none (owner: no image yet) |
