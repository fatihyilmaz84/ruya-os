# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; a Sonnet lead escalates hard-to-undo decisions to an Opus agent ("Model tiers"); complex and hard tickets get an Opus pre-build and code review**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). This file is the lead's session record.

## State after lead-57 (Sonnet, 2026-11-29; the owner was present all session)

- **Review range:** e2a8e62c..HEAD (the handoff commit). **Paper Plane `changes`:** not read. **Owner said: the NEXT lead builds the image (0.0.112); lead-57 built none.**
- **Merged (11, every gate green, last 2612 QML):** 1305 (shared bounded walker + `Dir::from_fd` in ruya-fs), 1295 (Platform1 store caps; `ruya-systems` crate = the one systems.toml parser), 1299, 1270 (`PLAY_REMOTE` in ruya-flatpak; AddRemote refuses `ruyaos-play-local`), 1312 part A (served job record in `ruya-jobs`), 1150 (**Apps section**; one `ArtGrid` for Games and Apps), 1341 (bundled runners install: the helper copies `runner.json` into meta/), 1313 (GameData1 CountEntries/EntriesOn, `extensions`), 1344 (**ruya-gamedata opens ROM fds with ruya-fs's confined walk and a mount-id check, no openat2**), 1342 (six VM-check fixes), 1347 (profile id skips an existing `ruya-<id>` user; helper `exists`; clearer wizard text). Docs: ADR-048 A10.1 amended (architect), A11.4, ADR-039 disc sets decided, 04 titles are `typeDisplay` Light, 04 section 6 details line.
- **Image 0.0.111** (built from e2a8e62c, CHAIN OK; Dell on it; exposure 0.8 SAFE for gamedata and platform) has NONE of the merges above. **VM queue on it: 22 of 28.** All 6 failures are explained and fixed in main: bundled (1341), roms fd/inplace (1344: `RestrictSUIDSGID` makes systemd answer openat2 with ENOSYS, reproduced and bisected), platform helper probe, session restart, launch-windows (1342).
- **Owner rule new:** multi-disc ROM sets are REQUIRED (memory `rom-multi-disc-required`); criteria are in the ROM tickets (1306, 1307, 1308, 1309, 1310, 1313 done). The Dell's first-run wizard hit a leftover `ruya-p1` after the 0.0.111 update (store moved, no migration); cleaned by hand, RUY-1347 fixed the cause.

## Do first
1. **Image 0.0.112:** `image-chain.sh 0.0.112 oci` from main HEAD (about 3.5 h). **Merge nothing into main while it builds** (it builds from the main checkout: lead-57 held merges for 3 h); builders in worktrees are fine; no `make-disk` beside `dev.ps1 test`.
2. **VM queue on 0.0.112** (safe order: sign-out modes last; see `scripts/vm-queue.ps1`): everything in the 0.0.111 list plus `vm-play-check.sh bundled launch-windows`, `vm-platform-check.sh` (helper), `vm-session-check.sh restart`, `vm-roms-check.sh service policy fd inplace xdev` (the first real ROM opens), `vm-profiles-check.sh create` (leftover-user case), `systemd-analyze security ruya-gamedata` (record in the baseline, RUY-1301). If launch-windows' pad is dropped after 60 s (prefix setup), move `prepare_pads` and the watcher to the second launch. Then `dell-update.sh 0.0.112`, `free-space.ps1`. The queue list is in RUY-390's comments.
3. **Ready/Backlog lanes** (complex ones need an Opus pre-build review: a read-only agent, then post it as the "Lead review before the build" comment, then Opus builder and Opus review; a Backlog ticket cannot be claimed: move it to Ready first): **1306** (the ROM consumer door; multi-disc criteria 11-13; add `known_system` and the 3 `limit-reached` mappings), **1309** (import helper), **1310**, **1307**, **1308**, **1315**; **1324** (a lost `ended` leaks grants: ruya-session), **1330** (job file B, the corrupt-file policy is decided in the ticket); shell: **838** Play with and the ROM Manager app (04 5.6; the design lacks the multi-disc states, comment on 1148), the small design items 1335, 1336 (+1338), 1337.
4. **Inbox** filed this session: RUY-1324..1355 (about 30, none blocking); RUY-1321 (`.play` icon) waits for the owner to name the surface and a design.

## Concerns (ranked)
1. Nothing of this session is VM-verified. 1344's and 1305's Linux tests passed in WSL (kernel 6.18); the mount-id rule needs kernel 6.8 or later (Fedora 44 has 7.3).
2. The host tests ran without the unit's seccomp filter, so host and CI were green while the image could not open a file: LEAD.md now says a ticket that changes how a service opens files is not Done before its VM mode is green; RUY-1349 adds a CI test.
3. The ROM chain is long (1306, 1309, 1310 are complex, then a shell batch); nothing player-visible for ROMs yet.
4. D: had 74 GB free at the end (about 12 GB per Rust lane); instruction budgets (root `CLAUDE.md` about 10.9 KB, shell/CLAUDE.md 7.6 KB) are still over. Next architect audit around lead-60.

## Process in lead-57
- **Worked:** Opus read-only pre-build reviews (1312 split in two before a builder started; found the unspecified corrupt-file policy); a VM boot by the lead with a leave-one-out bisect found the openat2 cause in minutes; digest agents for the logs; the architect answered one focused question (A10.1) with a better rule than mine (mount id, not st_dev); the Dell's PIN failure was diagnosed from its journal by an agent and verified by the lead.
- **Mistakes:** left RUY-1313 in Backlog so its builder could not claim it (move to Ready first); a builder's second report is lost when it "waits on background work": read the ticket's handoff and the branch instead; I merged five branches then gated once (fine, but a red gate would have needed a bisect).
- Process: LEAD.md line about VM-before-Done for file-open changes (RUY-1344); otherwise none.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-11-29 (lead-57) | e2a8e62c..HEAD | 11 merged (1305, 1295, 1299, 1270, 1312, 1150, 1341, 1313, 1344, 1342, 1347); filed 1324..1355 | round 2 on 1299, 1150, 1344, 1342; 2 real product bugs found by the VM (openat2 ENOSYS, bundled runner) and 1 on the Dell (leftover user) | 2612 QML, 0 failed (6 gates) | 0.0.111: 22 of 28, 6 explained and fixed; Dell updated, wizard bug fixed by hand |
| 2026-11-28 (lead-56) | d7c9b7ad..HEAD | 2 merged (1137, 1153), 1 closed (957) | none new | 2587 QML, 0 failed | none |
