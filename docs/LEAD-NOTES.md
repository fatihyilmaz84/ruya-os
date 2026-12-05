# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 % (tool definitions 43k), RUY-1507.

## State after lead-67 (Opus, 2026-12-05 13:58-; owner away from 14:15, "take the lead and continue"; handed off at about 55 % context)

- **Review range:** ac0415f2..HEAD. **Paper Plane `changes` cursor:** 13931. Plan: 5-hour 18 %, weekly 15 %.
- **Merged: RUY-1469 Kit-1b1** (de5273eb; Opus code review round 2 APPROVE after the lead's fix 1b323d4f: dead SoundPlayer.toggled, 3 spec lines; API and design reviews no blockers). Gate: full test 2639 QML, 0 failed (345 s). Worktree removed. Pushed at handoff.
- **Merged: RUY-1481 app-run** (40fc0465; Opus review APPROVE round 1; gate full test GREEN; worktree removed; VM checks queued on RUY-390).
- **In flight: RUY-1482** store floor part A (`D:\dev\RuyaOS-worktrees\RUY-1482`, `t/RUY-1482-store-floor`), **round 2** with its Opus builder in lead-67's session: the code review found three Flatpak-measured bypasses (first-`:` mode split, `\` escapes, `host-root` kept: now an allow-list) and the API review a doc error (exact spellings). If lead-67 did not finish it: look at the worktree's last commit and the ticket; when the round is committed and In Review, send the delta to `ruya-reviewer` (Opus) and `ruya-api-reviewer` (docs/developers changed), then merge. **RUY-1512 (high):** host-root missing from the A15 (a) global deny: architect amendment first.
- **Splits (Opus pre-build reviews, checked in code):** 1481 -> 1481 (app-run) + **RUY-1495** (watch reads StatusText, exact attach); 1482 -> 1482 (part A) + **RUY-1504** (Store1 display + shell, after 1469); RUY-1484 absorbed into 1482.
- **Architect general audit (b72586e0..ac0415f2), committed verbatim 4f95e0f4:** ADR-015 A3 (RuyaKit vs RuyaPlatform modules, kit app host, scheme-keyed fetch hooks, 1368 owns the ruyaos installation), ADR-048 A15 (g) (/run/ruya-ui kept read-only; it collided with A2.3) and (h) (extra-args may equal RUN_EXTRA_ARGS; image apps on the ruyaos runtime). Blockers added: 1482 and 1368 block 1390; 1368 blocks 1457. Filed 1496 (owner-decision), 1497-1503. Comments on 1480 (scheme hook), 1390, 1492, 1457.
- **Dell:** 0.0.114; Steam signed in (owner), Half-Life ran 14:03. 0.0.114 has no global override (pre-1456), so A15 (f) "Steam with the global" is still open (RUY-1486).

## Do first
1. RUY-1482 round 2 (above); RUY-1495 (1481 is merged: read it for Ready), RUY-1504 after 1482+1469, RUY-1480 after 1469 (rewrite its scope 2 per A3.4 first).
2. Image 0.0.115 after the pushes: VM queue (RUY-390) plus `vm-platform-check.sh sandbox`, and on the Dell `vm-session-check.sh steam-pause` + a Half-Life launch under the global override (RUY-1486).
3. Owner answer on **RUY-1496** (does the ROM Manager gate 5a? recommended: no). Meanwhile 1492, 1367, 1308, 1315 need a lead read and Ready (5a path).

## Concerns (ranked)
1. The floor: global half on the Dell only after 0.0.115; per-app half in flight (1482); spec gaps taken at the strict reading (1482 Scope 2).
2. RUY-1390's chain is long (1481 -> 1495 -> 1455; 1482, 1454; 1368 -> 1457 -> VM); 5a's own tickets idle (RUY-1496).
3. Linux-only parts of 1384 unverified until the VM run with a USB stick.
4. RUY-1477 (logind `closing` sessions of `-M user@` bridges) open; 1481/1495 add none.

## Process in lead-67
- `dev.ps1 shell` runs the full QML suite (300 s) and prints every lint: a lead check of a one-line fix should use `dev.ps1 qml <files>` and `docs`. Cost about 10k context here.
- Opus pre-build reviews again found a launch-breaking trap (1481: UnsetEnvironment=NOTIFY_SOCKET under Type=notify) and a misplaced read (Job has no ManagerLink): keep them for every complex ticket.
- Process: RUY-1507 filed (slim LEAD.md, recalibrate budgets to 400k); Claude Docs connector off (owner).

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-05 (lead-67) | ac0415f2..HEAD | 2 merged (1469 round 2 by lead, 1481); 1482 round 2; 2 splits | 1 blocking + 3 spec lines fixed (1b323d4f); architect: 3 ADR texts, 8 tickets; 6 more filed (1495, 1504-1507) | 2 gates GREEN, 2639 QML, 0 failed | none; Dell Steam signed in |
| 2026-12-05 (lead-66) | b2d67b55..ac0415f2 | 3 merged (1456, 1453, 1384); 1469 in flight; 3 splits | 1 round 2 (1384 pacer); API doc notes fixed (447406cd); architect A15 ruling; 12 filed (1480-1492) | 3 gates, 2639 QML, 0 failed | 0.0.114 queue OK (6 checks); Dell 0.0.114 |
| 2026-12-05 (lead-65) | 2c2ddede..b2d67b55 | 6 merged (1462, 1463, 1464, 1475, 1404); spike 1452 (hw); 1432, 1473 cancelled | 2 round 2s; A15 amendment; 1384 split; 5 filed (1475-1479) | 2 gates, 2639 QML, 0 failed | Dell spike; image 0.0.114 building |
