# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them).

## State after lead-66 (Opus, 2026-12-05 09:39-13:20; owner away, "keep working"; handed off at 59 % context)

- **Review range:** b2d67b55..HEAD (this docs commit). **Paper Plane `changes` cursor:** read it at the start (13812 at lead-66's start). Plan: 5-hour window 10 %, weekly 14 %.
- **Merged (3 tickets, all Opus-built, Opus-reviewed):** RUY-1456 (image half of the sandbox floor: global Flatpak override keyfile, tmpfiles `L+`, user.conf.d FLATPAK_USER_DIR, no-user dir, baseline keys + `lint-flatpak-global.ps1`, vm-platform-check sandbox; API review notes fixed by the lead in 447406cd), RUY-1453 (`ruya_flatpak::run_command` + `installation_for`, System for every id until RUY-1368; `lint-ids.ps1` became `lint-shared-homes.ps1`), RUY-1384 (GameData1 Import wiring; round 2: one pacer `ruya_jobs::pace::Pacer`, lead decision). Gates: 1456 docs-only reuse, 1453 full test 2639 QML 0 failed (317 s), 1384 reuse. All three worktrees removed.
- **In flight: RUY-1469 Kit-1b1** (Opus builder, worktree `D:\dev\RuyaOS-worktrees\RUY-1469`, branch `t/RUY-1469-kit-1b1`, from 42b925df). Its HANDOFF arrives in lead-66's session, not yours: look at the worktree's last commit and the ticket (In Review?); if the round's work is committed, dispatch `ruya-reviewer` (Opus) + `ruya-design-reviewer` + `ruya-api-reviewer` (surface:public-API) with "verify everything yourself". If the builder is still running there, don't start a second one.
- **Splits (Opus pre-build reviews, checked):** 1469 -> 1469 (Kit-1b1) + **RUY-1480** (Kit-1b2, ArtCard/ArtPalette fetcher hook); 1453 -> 1453 + **RUY-1481** (app-run, Type=notify, exact scope); 1456 -> 1456 + **RUY-1482** (classifier, store negation, Store1 display). Each has a "Lead review before the build" comment.
- **Architect (focused, not the general audit):** /run/media is not an escape class; committed verbatim to A15 (b)/(f) (fe51d7bc); 05 §8 honesty line; RUY-1483 (make removable_media real on the image).
- **Image 0.0.114** (77f633fa): CHAIN OK; VM queue OK (roms check/access/ident/import, romfetch unit, platform romlaunch); Dell on 0.0.114 (degraded only by the known bootloader-update, RUY-24).

## Do first
1. RUY-1469 review/merge (above), then push (`push-main.ps1`; Kit-1b1 changes shell/: the Fedora CI shell job runs, about 10 min). lead-66 pushed its own merges at handoff.
2. Image 0.0.115 from main after the push: VM queue `vm-platform-check.sh sandbox` + `caller`, `vm-session-check.sh check`, `vm-x11-check.sh`, `vm-roms-check.sh import` (needs a blank USB stick in QEMU). RUY-390 lists them.
3. Ready next: **RUY-1481** and **RUY-1482** (Backlog; both need a lead read and `state=Ready`; 1482 also RUY-1484's key rename first or with it), **RUY-1480** after 1469. Then DS-1 RUY-1403 before RM-0..4; RUY-1368 (flips `installation_for`, fixture renames).
4. **General architect audit is overdue** (last general one before lead-65). Run it early, under 50 % context.
5. Inbox filed this session: 1483-1488, 1490-1492 (1489 duplicate of 1228).

## Concerns (ranked)
1. Per-app escapes (xdg-config subpaths, xdg-run sockets, wildcards) stay open until RUY-1482; the global floor is host- and Dell-verified only (vm pending).
2. Steam running a game under the global override is unverified: the Dell has no signed-in Steam account (RUY-1486, owner action).
3. Linux-only parts of 1384 (O_PATH/statx/fstatfs, helper fds, Devices1 policy) unverified until the VM run with a USB stick.
4. RUY-1477 (logind `closing` sessions of `-M user@` bridges) still open; RUY-1481 must not add one (read StatusText over ManagerLink).
5. Instruction budgets: root CLAUDE.md 10.7 KB, shell/CLAUDE.md 8.0 KB after lead-66's pruning; still slightly over.

## Process in lead-66
- **Worked:** Opus pre-build reviews of three complex tickets each found a split and real traps (`--installation=ruyaos` before the installation exists would break every org.ruyaos.* fixture; tst_ruyakit must stay unlinked; a second JobChanged pacer). Telling the code reviewer a lead decision up front (one pacer) gave a clean round 2.
- **Cost:** three complex tickets were each about twice one Opus round. Lesson for planning: a complex ticket that both moves many files and adds a new C++ design, or spans three call sites plus a new wrapper, is two tickets at writing time.
- Process: none changed in LEAD.md.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-05 (lead-66) | b2d67b55..HEAD | 3 merged (1456, 1453, 1384); 1469 in flight; 3 splits | 1 round 2 (1384 pacer); API doc notes fixed (447406cd); architect A15 ruling; 12 filed (1480-1492) | 3 gates, 2639 QML, 0 failed | 0.0.114 queue OK (6 checks); Dell 0.0.114 |
| 2026-12-05 (lead-65) | 2c2ddede..b2d67b55 | 6 merged (1462, 1463, 1464, 1475, 1404); spike 1452 (hw); 1432, 1473 cancelled | 2 round 2s; A15 amendment; 1384 split; 5 filed (1475-1479) | 2 gates, 2639 QML, 0 failed | Dell spike; image 0.0.114 building |
| 2026-12-04 (lead-64) | bf3d5ebd..3bc0528d | 4 merged (1448, 1447, 1446, 1441); 1459 cancelled | 2 round 2s from lead review; Kit-1 split (1469); 3 inbox filed (1470-1472) | 2 gates, 2639 QML, 0 failed | none (owner) |
