# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes; **`stale-procs.ps1 -Stop` at the start and the handoff**; **4b.8 pace and machine load**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image **0.0.128**. It sleeps when idle: the unit `lead-keep-awake` holds it awake (the owner allowed it) and is gone after a reboot; stop it for sleep tests.

**Standing rules (owner, 2026-12-19 to 22):** ROM work and the new Home first; Opus builders and reviews for complex tickets; review each ticket against main before dispatch; merge trains, ONE gate per batch (`merge-gate.ps1` from PowerShell itself); the fold-in rule; keep the PC awake.
**Owner decisions, 2026-12-22:** 2:3 covers everywhere, the kit too; grids start at the left edge; holding Home opens the power card (approved); the Settings, Downloads and Notifications designs are approved; the game page (RUY-2141) is approved except two later text changes; keep building, do not stop for the weekly plan.

## State after lead-112 (Opus 5.6, 2026-12-22)

- **Pushed:** trains 7 to 12 (6d845550), train 13 if `git log origin/main` shows it. **Image 0.0.128** (4054a199, train 9) passed its VM queue and is on the Dell (logs `output/vm-0.0.128`, results on RUY-1638).
- **Train 13** (`t/train-13`, worktree `ADR-A25`): 2147, 2173, 2166, 2164, 2183, 2189, a fix for CI's `lint` job (red since train 11, a Windows path in `lint-vm-checks.ps1`), these notes. After its push: those tickets to Done, and look that CI is green again.
- **Weekly plan:** reset by the owner at 23:01 (0 % used); the next reset is Friday 2026-12-25 18:00 UTC. Go on at full pace.

Every lane has a "Handover:" comment on its ticket.

| Lane | Branch (worktree `D:\dev\RuyaOS-worktrees\RUY-n`) | State |
|---|---|---|
| RUY-1882 Pin, Hide, the title's stop | t/RUY-1882-home-menus (a241ec2d, WIP) | round 3: the menu scrolls at large text; undo checks, shots, lints missing, then delta review; needs the icon font |
| RUY-1883 Settings > Home, part 1 | t/RUY-1883-home-settings (1ff8b49e), on 1882 | built; merge 1882 into it, shots, tst_profile_admin again, reviews |
| RUY-2116 power card B1, then 2171 (B2, the look) | t/RUY-2116-guide-hold (dc55ef22); t/RUY-2171-power-card-look (12c0a890) on it | B1 approved; B2 built: undo checks, shots, lints, reviews missing; merge both together |
| RUY-2009 a port needs your copy, before install | t/RUY-2009-needs-copy-before-install (39f105b2, WIP) | written, the shell never compiled to the end |
| RUY-2177 top bar at 720p TR; 2180 focus ring on it; 2186 path lint; 2182 full name in Games | de7e3c1b; b4241298; c6859751; ad327668 (WIP) | 2177 and 2186 need reviews; 2180 needs its checks; 2182 has red tests |
| Game page design | `refs/heads/claude/game-page-design-1dc012` (46b35c56) | not merged: waits for the owner's yes on two text changes; then 2151 to 2157 |

**Merge conditions:** 1882 needs the icon font cut with three glyphs (`subset-icons.sh` downloads a 15 MB font and a pip wheel: the owner was asked, no answer yet), then its menu shots again. **No image and no Dell update with 1882 but without 1883**: a hidden row could not come back. 1882 and main (2083) clash in two rows of `04` only (keep both texts of "Options menu"; in "ROM game card" no Art card in search).

## Next, in order
1. Finish the lanes above, each through its review.
2. The hold tried with the owner on the Dell (2171), 2117, 2118; then the Hub tabs 2030 to 2038.
3. **Home:** 2077 (reorder; then 1883 part 2), 2091 (contract first), 2103 (design), 2069, 2070, 2068, 2075, 2076.
4. **ROM:** 2058 (design first), 1977, 1990, 1921, 2026, 2027, 2074, 2086, 2102, 2167, 2182.
5. **Approved designs to build:** 2126, 2131, 2137 are Ready; the rest 2127 to 2139. Overlay 2043 to 2045. Store 2178, 2184.
6. Scripts: 2186, 2181, 2187, 2172, 2087, 2050, 2010, 2056, 1975, 1976, 2079, 1378.
7. **Next image:** its VM list and the one-time resets (ruya-play `trust.json`, ruya-platform `profiles`, ruya-library's files) are on RUY-1638; install chip8 and rom-reader again with 2164. Run `play-vm-files.sh` and `sample-vm-files.sh` first, or the queue refuses (RUY-2168). On the Dell still to do: import the SNES and disc ROMs again, the zipped Dragon Ball Z, frame times of Home's rows and the cover grids, sleep (RUY-1620). 17 old update archives (about 65 GB) lie in its /var/tmp.

## Questions for the owner (asked; do not repeat as a closing question)
- The icon font download (above); the two game page texts; refuse a package from another maker when a game of that name left saves (RUY-2142; advice: refuse); join loose discs; the hero fades at 125 %; "See all" or a cap on Pinned; an own sentence per exit code; RUY-1953 art source; the lead model; an icon for the ROM Manager (RUY-1863).

## Lessons
- Before a gate run `lint-ci-lines`, `lint-test-members` and `lint-translations` too: train 10 lost a whole run to one CI line. Do not stop a `dev.ps1 test` halfway. The Linux job on a clean detached worktree finds races Windows never shows.
- Check In Review tickets, not only messages: a review waited unseen when a builder went on in one run. A ticket moved back to In Progress needs an assignee, or its builder can neither claim nor move it (EnigmaNL/PaperPlane#20).
- Give a builder a new worktree for the next ticket while the last one is in review.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-22 (lead-112) | edfa5187..train 13 | trains 2 to 13, images 0.0.127 and 0.0.128 | reviews stopped a grid with empty cells (2041), a blank Home (1881), a libdbus disconnect at 17 covers (1800), one broken app blocking every permission (2145), an invisible title and a lost focus (2083); two rare test races fixed (2100) | 3735 passed, Windows and Linux | 0.0.128 green but the known `library firstparty` (1863) and `session sleep` (1619); `rom-tile` race unproven (2172) |
