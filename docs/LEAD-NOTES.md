# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, keep-alive, `lead-clock.ps1 -Seen` when the owner writes, `stale-procs.ps1 -Stop` at the start and the handoff). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). Private matters are only in `output/LEAD-NOTES-118-state.md` (the repository is public).

**Owner's rules in force:** input (RUY-43) and profiles (RUY-2357) first, then arcade and PS3 (2424, 2425), then 2438. Tell the owner before an update, a restart, a sleep test, a screen change, sound or keys on the Dell **and on the OMEN**. On the Dell test as `p5` ("Testuser"); leave `p1` and the owner's SD card files alone. Never the Linux jobs beside the full Windows test. Small follow-ups are fixed in the branch. Opus for complex builds and reviews. Android: nothing now. Short, plain English.

## Do this first (handoff of lead-120, 2026-12-31 00:05)

1. **Push train 41.** Origin is `d3772b0e5` (train 40, CI green). Local main holds RUY-2500, RUY-2549, ADR-075 and these notes. **No full test result:** the owner stopped the session after about 55 minutes, no failure up to then. Run `scripts\merge-gate.ps1 > output\t41-gate.log`, then `bash output/linux-both.sh > output/t41-linux.log`, then `scripts\push-main.ps1`, then CI (its lint job now installs flatpak and ostree: first real run). Commit nothing before the push.
2. **RUY-2535** (sound proof), round 5: WIP `2e1bd4e56`, worktree RUY-2200. Scope: `output/2535-architect-r4.md` there; the builder's comment on the ticket says what is open. WSL must be quiet for its figures. The branch adds its own ADR (number 74) where main now has ADR-075: keep both, in order.
3. **Image 0.0.139** (`scripts/image-chain.sh 0.0.139 oci`) after the push: it is the open condition of RUY-2549 (final stage, `bootc container lint`, build time before and after, `imageinst`). VM queue: the last comment on RUY-390. C: has 81 GB free, D: 48.
4. **RUY-2558** (frame latency), `908d20db5`, worktree RUY-1626: the script and fixtures are ready, no game traced. **The owner was asked and has not answered:** wake the Dell's screen, run SuperTuxKart, LibreQuake and one small game muted as p5, with p5's "pause games in the Hub" off until the runs end. No game before a yes. The lead's five points are on the ticket.

## Goals running
- **Version B (owner: "Build version B"):** our own app runtime. 2549 approved, then 2550 (ROM Manager moves; Dell proof before the merge; two VM checks use `--command=sh`, which the runtime has not), 2552 (OMEN, on the owner's word), 2553 (KDE runtime out: only then the image gets smaller), 2554. 2551 waits for a PC with NVIDIA's driver.
- **Sound of a paused game (Mario on the OMEN):** 2535, then 2536 (never with the files of 0566c2ec3), 2537, 2538; Dell check with a real game. Not fixed for the owner yet.
- **Input lag in games (ADR-075):** 2558, 2559, 2560, 2561, then the scanout spike 783. About 48 ms on the OMEN, 12 ms expected: both calculated.

## Machines
- **Dell** 192.168.178.109: 0.0.138, on, at the profile chooser, nothing of ours running. Needs the owner's hands: 2303, 2352, 2330, 2290, two controllers (2500's pages too).
- **HP OMEN** 192.168.178.121 (host key alias .122): 0.0.138, off at the handoff. The owner plays on it. Its TV flickers at 1080p60 **and** 720p60 while the console sends standard timings at 60 flips a second; it stays at 50 Hz (2556; next: the Dell on the same HDMI input). The TV's own game mode made Mario feel better (2557). Asked, no answer: short stalls in Mario since my trace? Do not offer the OpenGL trial again.
- The ISO holds the dev SSH key: never publish it.

## Next lanes, in order (at most four)
1. **Input:** 2542 (the panes; its comments hold 2500's leftovers), 2534 with 2539 and 2526, 2541 with 2544 and 2547, 2543 with 2546, 2545, 2450 (VM), 2304, 2314.
2. **Profiles:** 2368 (2370 first), 2363 (complex), 2364 (after the owner's answers), 2508.
3. **From the OMEN:** 2504, 2506, 668 (NVIDIA's driver per card; never simply blacklist nouveau).
4. Free: 2555, 2514 then 2515 to 2517 (ADR-073), 2491 (Godot sample, texts, a signed-in Steam; then delete `F:\RuyaOS-tmp\godot-4.8`), 2510 to 2513 (lead review), 916 with 974.

## Clean-up
Free worktrees: RUY-2076, 2205, 1877, 2153, 2520 (after the push), lead-vm-0138. Branches `t/train-38-wrong-message`, `t/train-38-base` and the stash "WIP on t/train-38-check" are mine: look, then delete; the three older stashes are not. WSL: images `localhost/ruya-lasting-sound:*` and `ruya-r2535:1` after 2535, the untagged 4d5425565321, then a compact.

## Questions for the owner (asked; do not repeat as a closing question)
The game-asks card (2355): "Don't allow / Not now / Always allow"; a child answers for themselves; the card may offer to set a player name. Recommended: yes to all three. Older ones: `output/LEAD-NOTES-118-handoff.md`.

## Lessons
- **Ask what the owner already tried** before giving advice about their TV: I advised 60 Hz, they had tried it the night before.
- **Do not accept a leftover on one builder's reading.** "It silences only itself" was false; the reviewer measured it, and my decision fell.
- Reviewers' texts go on the ticket in the same turn: 2500 lost a round of design texts.
- Builder prompts name every lint their files touch: `lint-hint-resolver` was missing and cost 2500 a round.
- Before each gate: all `scripts/lint-*.ps1` on the merged tree and the changed QML test files on Fedora.

Process: no change in the repository. First candidates for `scripts/`: `output/linux-both.sh`, `output/linux-sdk.sh`, `output/lead-linux2.sh`, one command that runs all lints. Cache: 129 expired in agents (28.5 M tokens stored again); waits of 150 s often ran 450 to 600 s.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-30 (lead-120) | 777f0adc2..965a6ecbd | trains 38 to 40 pushed; 2305, 2360, 2482, 2486, 2494, 2499, 2500, 2502, 2531 Done; 2549 approved | fixtures without libsystemd (98 red cases); an app that silences its whole profile (2535); a hint lint (2500); filed 2532 to 2561 | trains 39b and 40 green with the Linux jobs and CI; train 41 stopped, no result | 0.0.138 built, on the Dell and the OMEN; `stop-save` passed on the Dell |

Paper Plane cursor: read `changes` from 26048.
