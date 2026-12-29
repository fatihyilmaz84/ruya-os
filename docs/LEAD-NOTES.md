# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, keep-alive, `lead-clock.ps1 -Seen` when the owner writes, `stale-procs.ps1 -Stop` at the start and the handoff). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). Private matters are only in `output/LEAD-NOTES-118-state.md` (the repository is public).

**Owner's rules in force:** input (RUY-43) and profiles (RUY-2357) first, then arcade and PS3 (2424, 2425), then 2438. Tell the owner before an update, a restart, a sleep test, sound or keys on the Dell **and on the OMEN**. On the Dell test as `p5` ("Testuser"); leave `p1` and the owner's SD card files alone. Never the Linux jobs beside the full Windows test. Small follow-ups are fixed in the branch. Opus for complex builds and reviews. Android: nothing now. Short, plain English.

## Do this first (the owner left it to this session, 2026-12-30)

1. **Push train 38.** Local main holds 2495, 2455, 2454, 2494, 2502 and 2481 on top of origin `777f0adc2` (train 37). **This state has had no full test and no Linux jobs** (the owner turned the PC off for the night, so the lead stopped the test after about 25 minutes, no result). All quick lints are green, and the changed QML files are green on Fedora. Run `scripts\merge-gate.ps1 > output\t39-gate.log` first, then
   `bash output/linux-both.sh > output/t38c-linux.log` (about 35 minutes; services changed, so all three jobs), then `scripts\push-main.ps1`, then CI. Commit nothing before the push.
2. Tickets: 2495, 2455, 2454, 2481 to Done. 2494 and 2502 name an open VM check: Done after it.
3. **Build image 0.0.138** (approved by the owner): `scripts/image-chain.sh 0.0.138 oci`, about 2 hours; needs 30 GB free on C: (43 now). Then the VM queue below. **Tell the owner before the Dell or the OMEN gets it.**

## VM queue on 0.0.138 (RUY-2474 has the full list)
New: `vm-session-check.sh stop-save` (2491); `vm-platform-check.sh chip8`, `vm-play-check.sh rom-door` and `lifecycle` (2494); `vm-play-check.sh check` with `clock_ahead_check` (2502); `vm-input-check.sh profiles`.
2491 stays open after `stop-save`: Steam's stop time on the Dell, the "known fault" texts (engines.md, fullscreen-and-lifecycle.md, `samples/godot-saves/Main.cs`), the Godot test again. Its files are in `F:\RuyaOS-tmp\godot-4.8`: delete them after that (owner: testing only).

## Machines
- **Dell** 192.168.178.109, 0.0.137, **asleep**; the owner was asked to press its power button. When awake: keep it awake (`systemd-run --unit=lead-keep-awake systemd-inhibit --what=sleep --mode=block sleep infinity`), note its MAC, then **2486**: copy `r2486-disk.py` from worktree RUY-1877 `output`, run `python3 r2486-disk.py /var/lib/ruya-input 500 300`. All under 8.3 ms: the ticket closes with f09d98f91; else build the write path.
- **HP OMEN** 192.168.178.122 (same SSH key), 0.0.137, the owner uses it: GTX 770 on nouveau, 1 TB data disk without partitions, Wi-Fi only (the wired driver is loaded, no cable). Found there: 2502 to 2506 and 2509 (Windows games need Vulkan 1.3 and the card offers 1.2; likely, not proven). **The owner said "not now" to the OpenGL trial.**
- The ISO of 0.0.137 is delivered: `F:\RuyaOS\ruyaos-0.0.137.iso`. It holds the dev SSH key: never publish it.

## Next lanes, in order (at most four)
1. **Input:** 2499 (a board first; the lead's decisions are on the ticket), 2500, 2450 (VM), 2304, 2305, 2314.
2. **Profiles:** 2360 (complex; 2481 is its first half; spoken colour names are in a comment), 2482, 2368, 2363 (complex), 2364 (after the owner's answers), 2508 (small, from 2481's review).
3. High from the OMEN: 2504 (install progress and "offline" at 95 %), 2506 ("Who's playing?" at 200 % on 720p).
4. Free lanes: 2496, 2497, 2478, 2461, 2465, 2467 to 2469, 2473, 2479, 2483 to 2485, 2487, 2488, 2492, 2493, 2498, 2501, 2503, 2505, 2507.

2290 waits for one move with the shell's card by an admin.

## Worktrees
Merged with train 38, free after the push: RUY-1626 (t/train-38-check), 2076, 2200, 2205; RUY-2153 is free. RUY-1877 holds 2486. After the push delete my branches `t/train-38-wrong-message` and `t/train-38-base` and the stash "WIP on t/train-38-check"; the three older stashes are not mine.

## Questions for the owner (asked; do not repeat as a closing question)
The game-asks card (2355): answers "Don't allow / Not now / Always allow"; a child answers for themselves; the card may offer to set a player name. Recommended: yes to all three. The points where 2355 and 2364 disagree are in the state log. Older ones: `output/LEAD-NOTES-118-handoff.md`.

## Lessons
- **Before each gate:** all `scripts/lint-*.ps1` on the merged tree (six at a time, 35 seconds), and the changed QML test files on Fedora (`output/lead-linux2.sh`, 5 minutes). Without them train 38 needed three gates: one red lint, then nine failures that only Fedora's Qt shows.
- Text that takes its width from its own `implicitWidth` stays cut on Fedora's Qt: measure with `FontMetrics` (2507 lists the others).
- Write a commit message after the result is read, not while the test runs: one claimed six green runs and five were red.
- A background job's exit code 0 says nothing: read "exit N" and GREEN or RED in its log.

Process: no change in the repository yet. First candidates for `scripts/`: `output/linux-both.sh`, `output/linux-sdk.sh`, `output/lead-linux2.sh` (with the worktree and the tests as arguments), `output/lead-sheet.py`, and one command that runs all lints.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-28 to 30 (lead-119) | b139f29b1..c2c26e01a | trains up to 37 pushed (37: nine tickets, eight Done), 38 merged (six tickets), not pushed | a PIN message cut on Fedora (2495); a signing key from the future that blocked every install (2502); avatar files missing from the gate's inputs (2481); filed 2501 to 2509 | train 38: stopped for the night, no result; train 37 green with both Linux jobs and CI | none: 0.0.138 is next |

Paper Plane cursor: read `changes` from 25662.
