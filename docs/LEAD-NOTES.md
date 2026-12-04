# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them).

## State after lead-63 (Opus, 2026-12-04; owner: "focus on the ROM Manager", then "keep building, no image tonight unless needed")

- **Review range:** dae3a965..57270459. **Paper Plane `changes` cursor:** 13652. Weekly plan reset 2026-12-04 18:00 UTC (about 5 % used at handoff).
- **Merged (4), all Opus-built and Opus-reviewed, gates green (2639 QML, 0 failed):** RUY-1414 (PW-2: LaunchItem rom:<id>, A13.3 consent rule, one launch turn, one GrantLaunch seat `lifecycle::grant_launch`), RUY-1445 (sevenz-rust2 0.27 with a memory limit, **Rust 1.93.1**: host `rustup default 1.93.1` done), RUY-1449 (tmpfiles ACL on /run/media/ruya-shell, gamedata ReadWritePaths romstage, helper Group=ruya-romstage), RUY-1418 (ID-1a: sha1 identification through ruya-romfetch, multi-disc titles without "(Disc N)", `match` persisted).
- **Spikes done on the Dell (hw):** RUY-1385 (import permissions), RUY-1391 (image Flatpak installation; app-path admission can be impersonated), RUY-109 (Fedora KDE6Platform//f44, extension per app, ui.json, evdev pads, in-kit OSK; prototype in `D:\dev\ruyaos-spikes\RUY-109`).
- **ADRs:** ADR-048 **A15** (architect: launch-bound identity, sandbox boundary), ADR-015 **A2** (lead: the extension as measured). **Owner decided RUY-1451 = (a):** sandbox escapes (session-bus, Flatpak talk, systemd1 talk) withdrawn console-wide, no re-grant. Known cost: ProtonPlus/pupgui2 lose Proton-GE management (RUY-35 becomes ours); Steam on the Dell holds none of these.
- **No image built (owner).** VM queue (RUY-390 comments) gained: `vm-platform-check.sh romlaunch`, `vm-roms-check.sh access`, `ident`, `import` re-run. Next image: 0.0.114.
- D: 107 GB free; no lead-63 worktree left. Two old design worktrees under `.claude/worktrees` (design-pad-silhouettes, design-rom-manager) are not mine: ask before removing.

## Do first (ROM Manager, in order)
1. Spike **RUY-1452** (lead, Dell): measure the escapes, the global-override deny list, `--instance-id-fd` timing, the scope hand-back, and what `[Instance] extra-args` holds for Session1's `--device=input` (RUY-1457 comment). Then RUY-1456 (enforce), 1453, 1455, 1457, 1454.
2. **RUY-1384** (I2b import wiring): now unblocked by 1449 and 1385; job folder mkdir + fchmod 0770 (never setgid), write through `Shared::write` so identification wakes. Opus pre-build review.
3. **Kit-1 RUY-1404**: Opus pre-build review with the RUY-109 findings (comment on it); runs alone in shell/qml.
4. **DS-1 RUY-1403** (lead design); **ID-1b RUY-1450** needs its acceptance criteria written from the review findings listed in it.
5. RUY-1368 and RUY-1390 descriptions need the A15 rewrite asked in their comments.
6. Inbox from lead-63: 1458-1468 (small; 1460/1465 are load flakes, 1462 one toolchain file, 1466-1468 identification follow-ups).

## Concerns (ranked)
1. Until RUY-1452/1456 land, an app holding session-bus or Flatpak talk can act as any app of its profile; the manager door stays closed (RUY-1390).
2. Four merges of Linux-only paths are host-verified only (import ACLs, identification socket, rom launch): the next image's VM queue is the proof.
3. Load flakes under lanes (RUY-1447, 1448, 1460, 1465).
4. The Dell: transient usr-overlay until reboot; a spike's `flatpak update` partly updated system Flathub apps; DS4 seated as p1's player 1.
5. Instruction budgets over (root CLAUDE.md 10.9 KB, shell/CLAUDE.md 7.6 KB); architect general audit due around lead-64.

## Process in lead-63
- **Worked:** spikes as Opus agents with full Dell rights and a 40-line cap (three in about 30 min each); Opus pre-build reviews reshaped every complex ticket; Opus code reviews caught two real defects (multi-disc title, stale security records); a reviewer's round 2 as a delta check on the same agent.
- **Mistakes:** a whole-tree grep stalled; a heredoc turned a `\` line continuation into a literal `\n` while resolving a merge (fixed by Edit before commit; use Edit for any text with backslashes, as CLAUDE.md says); D: fell to 9.7 GB with three Rust lanes plus gates (main's target was 41 GB: `cargo clean` after each gate).
- Process: none changed in LEAD.md.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-04 (lead-63) | dae3a965..57270459 | 4 merged (1414, 1445, 1449, 1418); 3 spikes (109, 1385, 1391) | round 2 on 1418, 1449; A15 + A2; owner decision 1451; 20 tickets filed (1449-1468) | 4 gates, 2639 QML, 0 failed; main deny red fixed | Dell spikes only, no image |
| 2026-12-01 (lead-62) | bb80744f..HEAD | 2 merged (1287, 1429) | 0 blocking; 2 inbox filed | 2638 QML, 0 failed | none run |
| 2026-12-01 (lead-61) | 350f257e..HEAD | 4 merged (1428, 1435, 1436, 1423) | 8 inbox filed | 2638 QML, 0 failed | image 0.0.113 built; Dell updated |
