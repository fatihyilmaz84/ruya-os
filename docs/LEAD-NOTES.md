# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them).

## State after lead-64 (Opus, 2026-12-04 22:26-00:30; owner: "start small, stop around 00:30, no image")

- **Review range:** bf3d5ebd..3bc0528d (+ this docs commit). **Paper Plane `changes` cursor:** 13739. Plan: 5-hour window reset 23:59, weekly about 6 %.
- **Merged (4 tickets, 3 merges), all reviewed (ruya-reviewer APPROVE), gates green (2639 QML, 0 failed, 307 s):** RUY-1448 (`dev.ps1 qml <names> -Repeat N`), RUY-1447 (cause: the first async Image load per process starts the pixmap reader + plugins, 12 s under load; warm-up in initTestCase), RUY-1446 (round 2: bound the hang case by the child's 60 s sleep, not a start time; round 1's ready file only moved the flake), RUY-1441 (romfetch deny ranges; round 2: systemd folds fe80::/64 into fe80::/10, VM check adjusted). RUY-1459 cancelled (two preamble names for two needs).
- **In flight at handoff: RUY-1462 + 1463 + 1464** (lane `D:\dev\RuyaOS-worktrees\RUY-1462`, branch `t/RUY-1462-toolchain`, 4 commits: root `rust-toolchain.toml`, archive.rs comment, deny.toml MPL drop, and **33 files of clippy fixes the rust-version 1.93 bump enabled**). If the builder's HANDOFF is not in the ticket, check the branch, then dispatch `ruya-reviewer` (whole lane, read the clippy diff for behaviour changes); merge-gate; `worktree-done`.
- **Kit-1 split (Opus pre-build review, lead-checked):** RUY-1404 = Kit-1a (Ready, first; full shape in its "Lead review before the build"), RUY-1469 = Kit-1b (Backlog, after 1a), app-side providers + KDE6Sdk build moved to Kit-3 RUY-1406 (comment). Each runs ALONE in shell/qml.
- **No image (owner).** VM queue (RUY-390) gained `vm-romfetch-check.sh unit`. Five Linux-only merges are host-verified only: next image 0.0.114 first.
- Two old design worktrees under `.claude/worktrees` are not the lead's: ask before removing.

## Do first (ROM Manager; owner asked for the estimate: about 8 lead sessions, two tracks)
1. Finish the RUY-1462 lane (above).
2. **Image 0.0.114** and the VM queue (romlaunch, roms access/ident/import, romfetch unit).
3. **Kit-1a RUY-1404** alone in shell/ (Opus builder + review). In parallel outside shell/: spike **RUY-1452** (lead, Dell), then RUY-1456; **RUY-1384** with an Opus pre-build review.
4. **DS-1 RUY-1403** (lead design) before RM-0..4; then Kit-1b, Kit-2, Kit-4.
5. RUY-1368 and RUY-1390 need the A15 rewrite; ID-1b RUY-1450 needs criteria.
6. Inbox: 1458, 1460-1468 (less 1462-1464), 1470-1472 (small).

## Concerns (ranked)
1. Until RUY-1452/1456 land, an app holding session-bus or Flatpak talk can act as any app of its profile; the manager door stays closed (RUY-1390).
2. Four merges of Linux-only paths are host-verified only (import ACLs, identification socket, rom launch): the next image's VM queue is the proof.
3. Load flakes under lanes (RUY-1460, 1465, 1471, 1472; 1446 and 1447 fixed in lead-64).
4. The Dell: transient usr-overlay until reboot; a spike's `flatpak update` partly updated system Flathub apps; DS4 seated as p1's player 1.
5. Instruction budgets over (root CLAUDE.md 10.9 KB, shell/CLAUDE.md 7.6 KB); architect general audit due around lead-64.

## Process in lead-64
- **Worked:** pairing tiny tickets in one lane (1448 → 1447 proof); the lead reading a 50-line diff before the reviewer caught a flake that was only moved (1446) and a systemd prefix fold (1441) in round 1, so each reviewer approved in one pass; one gate for two merges.
- **Cost:** simple Sonnet lanes still took about 55 min each, mostly the full `dev.ps1 test` per builder plus load from four lanes.
- **Note:** a version bump (rust-version) can enable new clippy lints across the workspace: a "one toolchain file" ticket became 33 files. Pre-build reviews of version bumps should say so.
- Process: none changed in LEAD.md.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-04 (lead-64) | bf3d5ebd..3bc0528d | 4 merged (1448, 1447, 1446, 1441); 1459 cancelled; 1462 lane in flight | 2 round 2s from lead review; Kit-1 split (1469); 3 inbox filed (1470-1472) | 2 gates, 2639 QML, 0 failed | none (owner) |
| 2026-12-04 (lead-63) | dae3a965..57270459 | 4 merged (1414, 1445, 1449, 1418); 3 spikes (109, 1385, 1391) | round 2 on 1418, 1449; A15 + A2; owner decision 1451; 20 tickets filed (1449-1468) | 4 gates, 2639 QML, 0 failed; main deny red fixed | Dell spikes only, no image |
| 2026-12-01 (lead-62) | bb80744f..HEAD | 2 merged (1287, 1429) | 0 blocking; 2 inbox filed | 2638 QML, 0 failed | none run |
