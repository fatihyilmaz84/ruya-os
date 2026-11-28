# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; a Sonnet lead escalates hard-to-undo decisions to an Opus agent ("Model tiers"); complex and hard tickets get an Opus pre-build and code review**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). This file is the lead's session record.

## State after lead-55 (Sonnet, 2026-11-28; the owner was present all session)

- **Owner rules new this session:** **Steam is ON HOLD** (formation RUY-956 paused 2026-11-22, reaffirmed 11-28; recorded in memory `steam-first-class`); order of work **.play first, then the ROM manager** (`play-packages-first`); **Phase 5 is split** (00 section 6: 5a = `.play` + the ROM door with a sample, 5b = Steam, resumes with the hold); the ROM sample is a **CC0 CHIP-8 emulator** (RUY-1315, ADR-048 A9); a rollback confirm pill is neutral, not danger (04).
- **Review range:** 337ab015..HEAD (the handoff commit). **Paper Plane `changes`:** not read.
- **Merged (12, every gate green):** 1247, 1265 (Play1 running-app guard through Session1.ListRunning), 1246 (Roll back row), 1279, 1286 (startup re-commit guard; `ruya-play.service` After=ruya-session), 1275 (profile signals reach followers after ADR-049; `signal_followers` lint), 1276 (`ruya_ids` system and entry ids), 28 (Store1 jobs v2 through libflatpak), 1154 (Platform1 permissions v2), 1316 (Store finds an app on any branch; `detail` on job records), 1317 (ruya-session: a read supersedes earlier signals, per sender), 1318 (VM check fixes). **Docs:** ADR-048 A9-A11, ADR-050, ADR-045 amendments.
- **Pushed:** 13 commits of lead-54 at the start; **EVERYTHING of this session is NOT pushed:** first run `.\scripts\push-main.ps1` (the Linux CI job runs, about 12 min). **GitHub CI not checked** (`gh run list -L 3`).

## In flight and held at handoff
- **RUY-1137** (ruya-platform own user, approved, round 2 at 47260289) and **RUY-1153** (`ruya-gamedata`, approved, 3400470f, STACKED on 1137): worktrees `D:\dev\RuyaOS-worktrees\RUY-1137` and `RUY-1153`. They were held for "the VM queue verifies ADR-049": it does (profiles create, helper, guests, lifecycle, private, security and the platform checks passed on 0.0.110; the follow signal lines passed). **Merge 1137** (merge main into its branch first: vm-platform-check.sh conflicts are likely again, resolve by hand), then 1153 (merge 1137 into it), gate, build the image. Their VM checks: `vm-platform-check.sh`, `vm-security-check.sh`, `vm-profiles-check.sh follow`, `vm-roms-check.sh service policy fd inplace`; re-measure ruya-platform's and gamedata's exposure.
- No builder is running. The gate of RUY-1318 may still be running when you read this: check `output\gate-1318.log` ends `EXIT 0` before you commit on `main`.

## Do first
1. Push (see above). 2. Merge 1137 then 1153 (above). 3. **Image 0.0.111 (`image-chain.sh 0.0.111 oci`, about 3.5 h; builders may run, no `make-disk` beside `dev.ps1 test`)**: 0.0.110 was built from b3c8bdcc and lacks 1316, 1317, 1318, 1137, 1153. 4. **VM queue in the SAFE order** (the queue signs in ONCE: never put `guests`, `follow` or other `# signs-out:` modes before `# needs: profile` checks; RUY-1318 makes it WARN): platform, platform perms, play (check, rollback, running, launch-windows, bundled), session (check, kill, restart), store (check, then perms, playmanaged, downloads: read the RSS lines for RUY-1284), devices events, library steam, security, then profiles (create, helper, guests, lifecycle, private, security, follow), roms (service policy fd inplace), `vm-session-check.sh display` then `vm-reboot-check.ps1 -PadShutdown`. Open on 0.0.110: `bundled` ended `invalid-package` (no problem code in the log: re-run alone with `journalctl -u ruya-play`), `launch-windows`: no winebus device held a virtual pad (flake or pad routing: re-run). Then the Dell update (`dell-update.sh`), reset the Dell, `free-space.ps1`.
2. **Lanes after that (.play first, then ROM):** RUY-1321 (a `.play` package icon, owner 11-28), 1293, 1270, 916 (spike), 777, 90; ROM: **1305 (Ready)**, 1295 (after 1153), 1313, 1312, then 1306 (the door), 1307, 1308, 1309, 1310, 1311, 1315 (CHIP-8); the old tickets 118, 144, 145, 148, 170 need re-scoping against ADR-048. Opus builders and Opus reviews for every complex one. A SHELL batch for the picker, card and ROM Manager app is not planned yet (04 section 5.6, canvas in RUY-1150).
3. **Inbox filed this session (plan or cancel):** 1281, 1283, 1284, 1287, 1288, 1289, 1290, 1291, 1292, 1293, 1294, 1297, 1298 (retire kept guest-role profiles), 1299, 1300, 1301, 1303, 1304, 1320, 1321, 1322, 1259 folded into RUY-20 (ADR-050). RUY-957 is a stale claim of the lead (In Review): finish or close it.

## Concerns (ranked)
1. Linux-only behaviour of 1275, 1317, 1316, 1137, 1153 is VM pending on the new image; 1317's serial order over the real bridge is decided only by `kill`.
2. The ROM chain is long (about 12 service tickets, then a shell batch): the owner's order is .play then ROM; nothing player-visible exists for ROMs yet.
3. D: had 60 GB free at the end (each Rust lane about 11 GB); instruction budgets (root `CLAUDE.md` about 10.9 KB, shell/CLAUDE.md 7.6 KB) are still over.
4. An architect audit was done this session (ADRs committed); the next one is due around lead-60.

## Process in lead-55
- **Worked:** Opus pre-build and code reviews found real defects in every complex ticket (1286 boot-order race, 1317 sender epoch, 1153 duplicated rules and vacuous tests, 1137 conflicts); a VM diagnosis agent that boots one VM and reads journals found two product regressions in minutes; the planning agent split 1155/1156 before a builder wasted rounds; digest agents for VM logs (the lead never read raw logs).
- **Mistakes:** (1) I widened 1153's scope to one shared rule without counting the writers: three extra rounds; before widening, grep every writer; (2) my pre-build review of 1286 missed a unit-ordering dependency (a new dependency on another service needs `After=`); (3) my first VM queue order put sign-out modes before sign-in checks; (4) I started the image build beside builders: no OOM happened, but it is a risk.
- Process: queue order warnings and manual-check skipping (RUY-1318, merged); otherwise none.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-11-28 (lead-55) | 337ab015..HEAD | 12 merged, 6 cancelled; filed 1275..1322 | round 2+ on 1246, 28, 1286, 1275, 1137, 1153 (4 rounds), 1317, 1318: all real; 2 regressions found by the VM (1316, 1317) | 2587 QML, 0 failed | 0.0.110: first queue 14/28, safe-order re-run: platform ok, 2 regressions fixed, Dell not updated |
