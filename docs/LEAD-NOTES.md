# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them).

## State after lead-65 (Opus, 2026-12-05 06:10-08:55; owner asked for the handoff)

- **Review range:** 2c2ddede..HEAD (this docs commit). **Paper Plane `changes` cursor:** 13812. Plan: 5-hour window about 20 %, weekly about 9 %.
- **Merged (6 tickets, 3 merges), all reviewed:** RUY-1462+1463+1464 (root `rust-toolchain.toml` 1.93.1 with the Linux target, rust-version 1.93 for every crate, clippy fixes; lead's round-2 fix; gate green 2639 QML, 368 s), RUY-1475 (round 2: `ruya-romimport-wire`, `ruya_seqpacket::send_with_fds`, one Cargo.lock walker `ruya-lock-walk`), RUY-1404 Kit-1a (RuyaKit module; Opus build, Opus review + API review, no blockers). RUY-1432, 1473 cancelled.
- **Gate for 1475 + 1404 green** (2639 QML, 0 failed, 284 s); both worktrees removed (D: 101 GB free).
- **Spike RUY-1452 done (Verified: hw, Dell):** escapes measured; the **architect's A15 amendment is committed** (00-overview, after A15.8): 11-token global override under /usr/share + tmpfiles `L+`, per-app negation in ruya-store, `FLATPAK_USER_DIR` on every `flatpak run`, `Type=notify` STATUS route, record ends at the first of four events. Scope comments on RUY-1453, 1455, 1456, 1368. No owner question (RUY-1451 (a)).
- **RUY-1384 split:** prep RUY-1475 merged, so **RUY-1384 is Ready** with the lead-65 "Lead review before the build" (Opus pre-build review, checked): Opus builder + review.
- **Image 0.0.114** (`image-chain.sh 0.0.114 oci`, at 77f633fa: before the 1475 and 1404 merges) was still building at handoff: read `output\chain\summary.txt`. If CHAIN OK: `vm-queue.ps1` with RUY-390's pending checks (romlaunch, roms access/ident/import, romfetch unit), then the Dell (`dell-update.sh 0.0.114`). RUY-1475's `vm-platform-check.sh` caller mode needs 0.0.115.
- Two old design worktrees under `.claude/worktrees` are not the lead's: ask before removing.

## Do first
1. Image 0.0.114 + VM queue + Dell (above). Push with `push-main.ps1` if this session's push did not happen (Kit-1a changed shell/: the Fedora CI shell job runs, about 10 min; Kit-1a's `tst_ruyakit` dladdr path has never run on Fedora).
2. **RUY-1384** (services, Opus) and **Kit-1b RUY-1469** (shell, alone in shell/qml; its comments hold lead-65 decisions: ArtCard goes to the kit behind a fetch hook, GlyphNote/ChartRow/ThemeRow move, ThemeSource read-only, `setProvider` private) in parallel.
3. **RUY-1453** and **RUY-1456** (A15 amendment; Opus pre-build review each; consider splitting 1456 into image+lint vs store negation).
4. **DS-1 RUY-1403** (lead design) before RM-0..4; RUY-1368 and RUY-1390 need the A15 rewrite; ID-1b RUY-1450 needs criteria.
5. Inbox: 1458, 1460, 1461, 1465-1468, 1470-1472, 1476-1479 (small).

## Concerns (ranked)
1. Until RUY-1453/1456 land, ProtonPlus and pupgui2 can `flatpak-spawn --host`, and unsandboxed code can pass as any instance (measured); the manager door stays closed (RUY-1390).
2. Linux-only merges host-verified only (import ACLs, identification socket, rom launch, procfs send): the VM queue is the proof.
3. RUY-1477: logind sessions of `systemd-run -M user@` bridges stay `closing` (ruya-session's launches too); once a 4-minute CreateSession stall on the Dell.
4. Load flakes under lanes (RUY-1460, 1465, 1471, 1472, 1479).
5. Instruction budgets over (root CLAUDE.md 11.0 KB, shell/CLAUDE.md 8.2 KB after Kit-1a): prune next session. A general architect audit is still due (lead-65 ran a focused A15 one).

## Process in lead-65
- **Worked:** the Opus pre-build review of RUY-1384 found half its scope already on main and a feature-gate trap (cargo unifies features), and split a clean prep ticket; delegating the Dell spike to an Opus agent kept the lead's context small.
- **Cost:** a spike agent briefed with `ssh root@...` failed (the Dell needs `-i ~/.ssh/ruyaos_dev`; see `scripts/dell-update.sh` SSHO). Brief every Dell agent with that line.
- **Note:** merging while an image builds is safe only when the branches touch nothing the remaining build stages read (check the Containerfile's COPY/bind sources).
- Process: none changed in LEAD.md.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-05 (lead-65) | 2c2ddede..HEAD | 6 merged (1462, 1463, 1464, 1475, 1404); spike 1452 (hw); 1432, 1473 cancelled | 2 round 2s (1462 lead fix, 1475 duplicate test code); A15 amendment; 1384 split; 5 filed (1475-1479) | 2 gates, 2639 QML, 0 failed | Dell spike; image 0.0.114 building |
| 2026-12-04 (lead-64) | bf3d5ebd..3bc0528d | 4 merged (1448, 1447, 1446, 1441); 1459 cancelled; 1462 lane in flight | 2 round 2s from lead review; Kit-1 split (1469); 3 inbox filed (1470-1472) | 2 gates, 2639 QML, 0 failed | none (owner) |
| 2026-12-04 (lead-63) | dae3a965..57270459 | 4 merged (1414, 1445, 1449, 1418); 3 spikes (109, 1385, 1391) | round 2 on 1418, 1449; A15 + A2; owner decision 1451; 20 tickets filed (1449-1468) | 4 gates, 2639 QML, 0 failed; main deny red fixed | Dell spikes only, no image |
