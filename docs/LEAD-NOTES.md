# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, keep-alive, `lead-clock.ps1 -Seen` when the owner writes, `stale-procs.ps1 -Stop` at the start and the handoff). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). Private matters are only in `output/LEAD-NOTES-118-state.md` (the repository is public).

**Owner's rules in force:** input (RUY-43) and profiles (RUY-2357) first, then arcade and PS3 (2424, 2425), then 2438; the order under "Next lanes" is the owner's of 2026-12-31. **On the Dell do not wait for a yes** (owner, 2026-12-31: "you have full access to the dell"): act, then tell; test as `p5` ("Testuser"), leave `p1` and the owner's SD card files alone. **On the OMEN** tell before an update, a restart, a sleep test, a screen change, sound or keys; a new image only on the owner's word. Never the Linux jobs beside the full Windows test. Small follow-ups are fixed in the branch. Opus for complex builds and reviews. Android: nothing now. Short, plain English.

## Do this first (handoff of lead-121, 2026-12-31 23:45)

1. **Push train 42.** Origin is `d31946ad5` (train 41); **its CI is red** on two timing faults in shell tests (`tst_game_controls_page`, `tst_home_rows`), fixed in `eb1407af3`. Local main also holds the merge of RUY-2562. Nothing of it is gated: `scripts\merge-gate.ps1`, `bash output/linux-both.sh`, `scripts\push-main.ps1`, CI. 2535 and 2558 join only if they are ready before the gate.
2. **RUY-2535** (sound proof), worktree RUY-2200, `4e3ab74ae`: the architect's round 6 is applied; `latency` 0/0/960 and `marks` passed. Left (a fresh Opus builder, quiet WSL; commands in the last comment): the reruns of `graph`, `loop`, `flatpak`, `restart`, `targets`, `profiles`, `silent` and `graph before`, all lints, `dev.ps1 test`, Outcome. Then review (Opus), merge (its ADR, number 74, goes before ADR-075), then **RUY-2536** (the fix in the product; never with the files of 0566c2ec3).
3. **Image 0.0.139** (`scripts/image-chain.sh 0.0.139 oci`) after the push; `scripts\free-space.ps1` first (D: 43 GB free, C: 77). Open condition of RUY-2549 (final stage, `bootc container lint`, build time before and after, `imageinst`). VM queue: the comments on RUY-390, now with RUY-2562's `imageinst` and `manage` (three small fixes on that ticket go with what the run shows).
4. **RUY-2558** (frame latency), `41bc09bc6`, worktree RUY-1626: all Dell runs done, table in its Outcome. Left: the revert check in the HANDOFF comment, `dev.ps1 test`, review, merge. At 60 fps the picture is 48 ms old, as ADR-075 said, so 2559 goes ahead (notes on 2559). LibreQuake runs 26-36 fps there.

## Goals running
- **Version B** (our own app runtime): 2550 is split: **2562** (part A, merged), B (BaseSdk, pre-stage, tests) and C (the switch, Dell proof before the merge) stay in 2550; the lead review of 2026-12-31 on it is the plan for both. Then 2552 (OMEN, on the owner's word), 2553 (KDE runtime out: only then the image gets smaller), 2554. 2551 waits for a PC with NVIDIA's driver.
- **Sound of a paused game** (Mario on the OMEN): 2535, 2536, 2537, 2538; Dell check with a real game. Not fixed for the owner yet.
- **Input lag** (ADR-075): 2558, 2559, 2560, 2561, then the scanout spike 783. Pad to virtual pad was measured long ago: 0.11 ms (RUY-842); in 0.0.138 a press can wait on a write (fixed by 2486, in 0.0.139, stall not measured).

## Machines
- **Dell** 192.168.178.109: 0.0.138, on, at "Who's playing?" (p1 has two paused games, locked). Needs the owner's hands: 2303, 2352, 2330, 2290, two controllers (2500's pages too).
- **HP OMEN** 192.168.178.121 (host key alias .122): 0.0.138. The owner plays on it. Its TV flickers at 1080p60 and 720p60; it stays at 50 Hz (2556). Do not offer the OpenGL trial for OutRun again.
- The ISO holds the dev SSH key: never publish it.

## Next lanes, in order (owner asked for two lanes on 2026-12-31)
After the weekly reset (2027-01-01 19:00 local; 87 % used at the handoff, only finish open work before it): 2536, 2550 B, 2559 (Opus), then **input** (2542, its comments hold 2500's leftovers; 2534 with 2539 and 2526; 2541 with 2544 and 2547; 2543 with 2546; 2545; 2450; 2304; 2314), **profiles** (2370 then 2368; 2363 complex; 2508), **OMEN** (2504, 2506, 668: never simply blacklist nouveau). Free: 2555, 2514-2517 (ADR-073), 2491 (then delete `F:\RuyaOS-tmp\godot-4.8`), 2510-2513, 916 with 974.

## Clean-up
Free worktrees: RUY-2076 (after the push), 2205, 1877, 2153, 2520, lead-vm-0138. Branches `t/train-38-wrong-message`, `t/train-38-base` and the stash "WIP on t/train-38-check" are a lead's: look, then delete; the three older stashes are not. WSL: after 2535 the images `localhost/ruya-lasting-sound:*` and `ruya-r2535:1`, then a compact.

## Questions for the owner (asked; do not repeat as a closing question)
The game-asks card (2355): "Don't allow / Not now / Always allow"; a child answers for themselves; the card may offer to set a player name. Recommended: yes to all three.

## Lessons
- **Do not name an ADR in these notes before it is on main:** `lint-adr-refs` fails and costs a gate run. After writing the notes run `lint-adr-refs` and `lint-text`.
- **GitHub's Fedora finds timing faults the local Linux run passes:** watch CI after every push.
- A measuring builder needs a quiet PC: tell the other lane to write only, no WSL, no test.

Process: no change in the repository. Candidates: `lint-adr-refs` in `.githooks/pre-commit`; `output/linux-both.sh` and `output/all-lints.sh` into `scripts/`. Cache: waits of 150 s ran 300 to 1200 s nine times under load.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-31 (lead-121) | 965a6ecbd..05a14cdd8 | train 41 pushed; 2562 merged; 2558 runs done; 2535 round 6 | a proof line made a recorder one quantum late (architect); 2 CI timing faults (fixed); filed 2562, inbox 2564 | train 41 green with the Linux jobs; CI red; train 42 not gated | none |

Paper Plane cursor: read `changes` from 26074.
