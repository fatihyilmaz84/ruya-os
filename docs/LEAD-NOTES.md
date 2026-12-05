# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-69 (Opus, 2026-12-05 20:04 - 2026-12-06; owner present; stopped on the owner's "no other tasks after this")

- **Review range:** 17cd361e..HEAD. **Paper Plane `changes` cursor:** 14088. Nothing in flight; no worktrees of the lead's (two `.claude/worktrees/design-*` belong to design sessions: leave them).
- **Merged:** RUY-1480 (Kit-1b2; 3 rounds: r2 disk cache via a QQmlNetworkAccessManagerFactory + AlwaysCache, r3 AppArt hands the picture to its Image, `pictureReady`; full gate GREEN 2648 QML). RUY-1515 (VM fixtures carry their own python3/Qt through `scripts/lib/vm-flatpak-rt.sh`, no host-os; lint-vm-checks refuses exact globally-denied grants, function marker fails closed; 2 rounds; gate full GREEN). RUY-1308 (roms.md, samples/rom-reader + CC0 `ruya_rom_materialise_set()`, descriptor-first XML text, mock order check, conformance BIG = cue + 127; Opus + API APPROVE r1; lead ran ci-samples-linux.sh in WSL green).
- **Architect (focused):** c3e59182 commits A11.7 amendment (helper returns members[0]; descriptor first, primary never first) and the A15 (i) count (up to 18 entries).
- **Ready for dispatch: RUY-1512** (global deny = classifier projection). Opus pre-build review and the architect count fix are on the ticket (circular projection test via escape.rs:152, sf_classes host-root, 7 unit cases to rewrite, 01-platform.md:137 and permissions-and-sandbox.md:55). Opus builder; Opus + API review.
- **Image:** none built this session (owner rule: one per batch after merges). Dell still 0.0.114.

## Do first
1. Build ONE image (0.0.115) of main: the VM queue on RUY-390 (lead-68 list + lead-69 comment: platform check/romlaunch/manage, session check/display/-Shutdown + time the Qt runtime export, x11, rom-fd spike, art cache dir, `rom-reader` with the binary built by hand in WSL until RUY-1531) + Dell steam-pause and Half-Life under the global (RUY-1486). Consider dispatching RUY-1512 first so the sandbox check rides the same image.
2. 5a next: RUY-1315 (chip8; read against 1308's Outcome and the A11.7 amendment), RUY-1367 (needs a Claude Design canvas first), RUY-1492 (inbox, plan it).
3. Plan the inbox from lead-69: RUY-1527 (art cache VM check), 1528 (remaining runtime builders onto the lib), 1529 (rom-reader teardown + doc notes), 1530 (gamedata enforces descriptor-first; vm-roms seed fixtures break A11.7), 1531 (vm-queue builds rom-reader).

## Concerns (ranked)
1. Nothing merged since lead-66 is VM-verified; the queue is long. RUY-1515's runtimes (python lib-dynload, Qt plugins) are proven only by host fixtures.
2. Floor: host-root still granted to .play and image apps until RUY-1512.
3. RUY-1530: the real gamedata index does not enforce A11.7's order and the vm-roms seed violates it.
4. RUY-1477 (logind `closing` sessions) open; Steam goal paused (owner).

## Process in lead-69
- Pre-build reviews again rewrote every ticket (1515 missed the Qt client and three runtime copies; 1308 hit an ADR contradiction; 1512 had a circular test). Keep them.
- Builders twice stopped "waiting on background work" with the round committed and no HANDOFF delivered; checking the worktree's last commit and sending it to review worked both times (LEAD.md 4b.4 already says so). Process: none new.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-05 (lead-69) | 17cd361e..HEAD | 3 merged (1480 r3, 1515 r2, 1308 r1) | 3 pre-build reviews rewrote 3 tickets; 2 blocking (1480 r2 double fetch on switch; 1515 -Shutdown lib); architect A11.7 + A15 (i) count; 5 filed (1527-1531) | 3 gates GREEN (2 full: 2648 QML, 0 failed) | none; ci-samples-linux green (WSL) |
| 2026-12-05 (lead-68) | b3fa54da..17cd361e | 3 merged (1504, 1495, 1307 r2); 1480 r2 in flight | 4 pre-build reviews rewrote 4 tickets; 1 blocking (1307 r1); architect A15 (i); 13 filed | 3 gates GREEN (1 full: 2641 QML) | none; 0.0.115 stopped (owner) |
| 2026-12-05 (lead-67) | ac0415f2..b3fa54da | 3 merged (1469, 1481, 1482); 2 splits | 1 blocking + 3 spec lines fixed; architect: 3 ADR texts, 8 tickets; 6 more filed | 3 gates GREEN, 2639 QML | none; Dell Steam signed in |
