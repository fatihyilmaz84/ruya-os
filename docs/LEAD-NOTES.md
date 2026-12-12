# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up merged worktrees with `scripts\worktree-done.ps1` or reuse them with `scripts\worktree-reuse.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-85 (Sonnet, 2026-12-12; ended at about 60 % context)

- **Review range:** `1358dcba..HEAD` (lead-84's range `a35a6557..0983010b` was reviewed through its merge gates). Pushed at the end of lead-85 unless a line below says otherwise.
- **Owner decision, 2026-12-12: tonight is for BUILDING (build loop, builders and reviews), the image build is TOMORROW.** Do not start an image tonight. Tomorrow's lead: step 1 of the list below.
- **Merged this session (host-tested, all VM pending, NO image since lead-83):** RUY-1683 (PW-3b-1, ROM launch through the one launch path, `launchAnswered`, mock resolver), RUY-1685 (PW-3d, Store1 `systems` key, filtered StorePage, picker Store row), RUY-1702 (PW-3b-2, the ROM game page: status lines, choose state, drive reason). Merge gates green (last: 2793 passed, 0 failed, 257 skipped). Image fix `c4861c03` (sha256sum instead of `cmp` in `image/flatpak/build-installation.sh`, from RUY-1668): only `bash -n`-checked, the next image is its proof.
- **Image 0.0.118 FAILED after 164 min** at that `cmp` (the `first-party` stage has coreutils only). RUY-1707 (fast check for tool gaps in stage scripts). The cleanup (`free-space.ps1`) ran twice: F: has about 36 GB free (guard 30). Its worktree is removed; make a new one from `main`.
- **RUY-1390 (M2b-2, open the manager door): approved, NOT merged**, worktree `D:\dev\RuyaOS-worktrees\RUY-1390`, branch `t/RUY-1390-open-door`, commit `b78e5d69`. Merge only after the batch image is green; then `scripts/conformance.sh` (WSL, `--features dev-mock`, `dbus-run-session`: its 15 manager cases never ran), then RUY-1678 (`vm-platform-check.sh manage`) on the following image.

## Next, in order
1. **Tonight (build loop):** RUY-1684 (PW-3c: gear for `.play` and 2+ installations, now unblocked; review it first, Opus builder). Then simple tickets that need no lane fights: RUY-1705 (`!st.started` guard), 1706 (picker Store row hint `A` Open, long system names, loading state), 1704 (toast title budget, 04), 1350, and the lead-84 inbox 1687-1699 (1693/1694 picker polish, 1695 QML wait cap, 1698/1699 flakes). Plan the older inbox (1669, 1671-1676, 1680-1682, 1700, 1701, 1703, 1707) as the context allows. Pre-review every complex ticket with an Opus agent and rewrite the description (not only a comment). RUY-1708 (gear on every game, owner 2026-12-12) needs a design pass of the rows per game kind, then waits for 1684.
2. **Tomorrow (image):** `scripts\free-space.ps1` if F: is under 30 GB; then a detached worktree of `main` (Git for Windows), copy `image/bib/config.toml`, `wsl -d FedoraLinux-44 -- bash -lc 'cd /mnt/d/dev/RuyaOS-worktrees/<w> && scripts/image-chain.sh 0.0.118 oci'` in the background, a Monitor on its `output/chain/summary.txt` (verdict line `CHAIN OK|FAILED`). Expect 3-5 h (podman cache is pruned by free-space, RUY-771). No test runs while `make-disk` runs.
3. VM queue (`scripts\vm-queue.ps1`): `vm-platform-check` `sandbox`, `imageinst` (log the raw `runtime-extensions` value: if the real manager app's console launch mounts an extension the image does not deploy, the door refuses the real app), `romlaunch`; `vm-roms-check policy`; `duplicate-id`, `restart` (1666), `vm-store-check check`. Comment results on RUY-1638. Then merge 1390.
4. Owner decisions open (unchanged): upgrade the Paper Plane server to 0.38.0; WSL vhdx off the USB drive (RUY-957: F: is slow and fills); `worktree-done.ps1 -Leftovers -Remove`; leftover worktrees `D:\dev\RuyaOS\.claude\worktrees\design-*` and `D:\dev\RuyaOS-worktrees\image-0.0.116`.

## Concerns (ranked)
1. Nothing merged in lead-83/84/85 is VM-proven; 1457, 1668, 1673, 1677 are security boundaries and 1390 opens the door. The batch image is overdue (and its first build died on a missing tool).
2. A runaway `ro-self-test-*\...\dev.ps1 test` chain (the website project RO, not RuyaOS) once starved the CPU and made builder runs red; look for it if load flakes reappear (`Get-CimInstance Win32_Process | ? CommandLine -match ro-self-test`).
3. Image build cost: 3-5 h per image on the USB-hosted WSL disk; F: is nearly full.

## Process in lead-85
- Opus pre-reviews of 1683 and 1685 rewrote both tickets (1685 lost its Search option; 1683 split into 3b-1/3b-2): worth the cost. Always rewrite the description.
- **Never `grep -r` over `services/` (the 30 GB `target`)**: it hung a commit for 10 min. Use `git grep` or the Grep tool.
- A long-running image step can fail on a tool the host has and the stage lacks (RUY-1707).
- Process: none beyond the above.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-12 (lead-85) | 0983010b..1358dcba | 3 merged (1683, 1685, 1702 in 2 rounds); 1390 held; image 0.0.118 failed | 1 blocking (Back starts the game, fixed in 1702 round 2), 2 spec gaps (1 applied); 8 inbox filed (1703-1708) | GREEN (gates: 2776 and 2793 passed, 0 failed) | none (image failed at `cmp`) |
| 2026-12-12 (lead-84) | a35a6557..HEAD | 4 merged (1677, 1673, 1415 in 2 rounds, 1692); 1390 approved, held for the image | 1 blocking (flaky test, fixed in round 2), 0 in 1677/1673; 4 spec gaps; 14 inbox filed | GREEN (2736 passed 0 failed) | none |
