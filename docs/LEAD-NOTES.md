# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-68 (Opus, 2026-12-05 16:28-; owner away 17:00-19:30, then back; handed off at 67 % context)

- **Review range:** b3fa54da..HEAD. **Paper Plane `changes` cursor:** 13959 (+ this session's events). Plan at handoff: 5-hour 57 %, weekly 26 %.
- **Owner answered RUY-1496: option a** (5a closes without the ROM Manager; 00 §6, c16d3eeb). New formation **RUY-1513 Phase 5a**: 1307 -> 1308 -> 1315, plus 1367 (design first) and 1492.
- **Merged: RUY-1504** (e8955681; Store1 `console` list from `escape::floor`, `console-withdrawn`; Opus APPROVE r1, design no blockers, 04 gap fixed a7e70ced; gate GREEN by reuse). **RUY-1495** (45f1d6b7; exact instance attach, 5 s identify window, unidentified run -> `launch-failed`; Opus + API APPROVE r1; API doc notes fixed 7ebbbf8b; gate full test GREEN 2641 QML). **RUY-1307** (ce34b7c6; round 2 fixed hash ids surviving a `roms.<system>`/`roms.all` withdrawal and the lookup_done race; Opus delta APPROVE, API no blockers; gate GREEN by reuse). Pushed 7ebbbf8b; push again at handoff.
- **In flight: RUY-1480 round 2** (Changes Requested: the builder's real fix, ArtPalette never had an engine since T-281, turns on a second GET of every remote picture). Lead decision fix (a): a QQmlNetworkAccessManagerFactory with a shared QNetworkDiskCache (CacheLocation/art, 64 MiB) set in the shell's one engine setup, AppArt asks the palette once its Image is Ready, ShellArtFetcher PreferCache, a one-request test; merge main. Worktree D:\dev\RuyaOS-worktrees\RUY-1480, branch t/RUY-1480-kit-art. If the builder's round 2 is committed and not In Review, check the worktree; dispatch an Opus ruya-reviewer for the delta (round-1 review is on the ticket), then merge and gate.
- **Architect (focused, RUY-1512):** ADR-048 A15 (i) committed verbatim (1f3f3448): the global deny is the classifier's finite projection (host-root and up to 17 bare tokens). RUY-1512 rewritten for a builder (blocked by 1504, now unblocked). **RUY-1515 (high, Ready):** VM fixtures carry their own python3; the global denies `host-os`, so manage/romlaunch/session/x11 checks break on any image with the global until it lands. RUY-1510 ruling recommended in a comment.
- **Image:** 0.0.115 started at session start from b3fa54da and **stopped by the owner after 2 h** (premature: stale main, fixtures broken by the global). New LEAD.md rule: one image per batch, after merges. No image built this session; Dell still 0.0.114.

## Do first
1. Finish RUY-1480. Dispatch **RUY-1515** first (it unblocks the VM queue), then RUY-1512 (unblocked) and RUY-1308 (unblocked; read it against 1307's Outcome: the mock's `answer` command, scenario entries, hash answers need the matching ids).
2. Then ONE image (0.0.115) of main with 1504, 1495, 1307, 1480, 1515: VM queue on RUY-390 (store perms, play perms, session check/restart, x11, platform roms and sandbox) + Dell `steam-pause` and a Half-Life launch under the global override (RUY-1486).
3. RUY-1367 (shell picker + import sheet) needs a Claude Design canvas before builders: the 5a path waits on it after 1315.

## Concerns (ranked)
1. Floor: global half reaches the Dell only with the next image; host-root still granted to .play and image apps until RUY-1512.
2. VM queue is long and partly blocked on RUY-1515; nothing in this range is VM-verified.
3. RUY-1390's chain (ROM Manager) continues after 5a; keep RM-n after RM-0 from Done before 1390 is VM-proven.
4. RUY-1477 (logind `closing` sessions) open.

## Process in lead-68
- Process: LEAD.md "one image per batch, after its merges" (owner correction). Opus pre-build reviews found blocking gaps in all four tickets (1495 signal path; 1504 contract semantics; 1480 drive-path classifier + kit network lint; 1307 mostly built, stale criteria) and a real bug each in two builds (ArtPalette never had an engine since T-281; hash grants survived withdrawal).
- Dell diagnosis (owner ask): dead pad after the screen saver is **Steam's own Big Picture saver** leaving X focus on its overlay window; filed RUY-1525 (saver off per profile) and RUY-1526 (architect: X focus keeper), both in the paused Steam goal (owner: keep paused).
- `pkill -f` inside `wsl bash -c` kills its own shell (exit 15); stop a chain by PID and `podman kill`; the `podman run` client may need `kill -9`.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-05 (lead-68) | b3fa54da..HEAD | 3 merged (1504, 1495, 1307 r2); 1480 r2 in flight | 4 pre-build reviews rewrote 4 tickets; 1 blocking (1307 r1); 04 gap + 2 API doc notes fixed; architect A15 (i); 13 filed (1512 rewrite, 1514-1524) | 3 gates GREEN (1 full: 2641 QML, 0 failed) | none; 0.0.115 stopped (owner) |
| 2026-12-05 (lead-67) | ac0415f2..b3fa54da | 3 merged (1469, 1481, 1482); 2 splits | 1 blocking + 3 spec lines fixed; architect: 3 ADR texts, 8 tickets; 6 more filed | 3 gates GREEN, 2639 QML | none; Dell Steam signed in |
| 2026-12-05 (lead-66) | b2d67b55..ac0415f2 | 3 merged (1456, 1453, 1384); 3 splits | 1 round 2; architect A15 ruling; 12 filed | 3 gates, 2639 QML | 0.0.114 queue OK; Dell 0.0.114 |
