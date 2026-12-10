# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up merged worktrees with `scripts\worktree-done.ps1` or reuse them with `scripts\worktree-reuse.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-80 (Sonnet, 2026-12-10; owner: "two lanes", "image build can be skipped if not needed", "keep building", "keep the session alive"; handed off at 56-60 % context)

- **Review range:** 4757005e..HEAD. Read `git log --oneline 4757005e..HEAD` and Paper Plane `list state=In Review`.
- **Merged and Done (every gate GREEN; the RUY-1659 gate was red once on `tst_wallpaper`, a load flake while the WSL build ran, GREEN on rerun):** RUY-1653 + 1656 (dev.ps1 deny fetch, redirect note), 1580 (tst_notifications waits for the row), **1644** (`installation_for` returns Image for `org.ruyaos.*`: `IMAGE_APP_PREFIX`; VM modes `vm-session-check.sh duplicate-id`, `vm-platform-check.sh imageinst`; Opus APPROVE), 1657 (`Invoke-NativeCaptured` for cargo deny), 1659 (the `.play` id refusal uses `IMAGE_APP_PREFIX`), 1660 (cmake configure through the helper), 1661 (tst_wallpaper copy-limit race). Pushed up to 1644 (`7c3cf596`, Linux CI shell job passed); **1657, 1659, 1660, 1661 are merged but not pushed: run `scripts\push-main.ps1`.**
- **In flight (their notifications go to the lead that started them; if this lead is gone, read the ticket):**
  - **RUY-1421** (builder, worktree `D:\dev\RuyaOS-worktrees\RUY-1421`, branch `t/RUY-1421-rom-manager-boundary-checks`): narrowed to checks (1) kit-boundary, (2) Library1 PlayWith contract, (3) romfetch/gamedata unit lint (see its "Lead review" comment). Check (4) is **RUY-1662** (`vm-rom-manager-check.sh`, blocked by RUY-1457 and 1390). When it is In Review: review the diff, merge, `merge-gate.ps1`, `worktree-done.ps1`.
  - **Image 0.0.117 chain** (`image-chain.sh 0.0.117 oci`, in WSL, started 2026-12-10 ~15:30 UTC, ~3-4 h) in the worktree `D:\dev\RuyaOS-worktrees\image-0.0.116` (detached at `7c3cf596`: has 1642, 1643, 1644, not 1657-1661, which touch no image content). Summary: `output\chain\summary.txt` there (it reads "at unknown": the worktree gitdir is not readable in WSL, harmless). It ends with the oci-archive on F:. Then free-space.ps1, then the VM queue.
- **Next, in this order:** (1) the VM run on the image (RUY-1638 comments: every fixture check renamed by RUY-1642, `vm-platform-check.sh romlaunch perms imageinst`, `vm-session-check.sh duplicate-id`, `vm-library-check.sh image`, `vm-roms-check import`, sleep pass 2; name the new modes with `-Checks`); record each result on its ticket; the h.2 answer (which runtime-path an image app gets when /var holds the same ref) and `[Instance] extra-args` feed RUY-1457. (2) Measure RUY-1368 D: `podman history` (two COPY layers), image delta, oci-archive size, CI image job disk and 90 min timeout; then move RUY-1368 to Done. (3) Dispatch **RUY-1457** (Opus pre-review first), then **RUY-1390**, then RUY-1416, RUY-1662.
- **Goal "fully working ROM Manager" (owner asked 2026-12-10):** about 9-11 tickets: 1368 D, 1457, 1390, 1416, 1415 (+ design RUY-838), 1367 (+ design) with 1492, 1421, 1662, and the Platform extension re-scope RUY-1406; RUY-170 (Ruya Web upload) needs RUY-168 (Ruya Web foundation, not built) and is not on the USB path.
- **Inbox lines still to file** (1643 Opus review): a second first-party app, GL for image apps on NVIDIA, CI image job (timeout 90 min, bwrap under rootless `--privileged`), reproducible layers (`SOURCE_DATE_EPOCH`), bind mount `rw=true`. RUY-1639 has no criteria. The `cargo test -q` BrokenPipe noise stays on RUY-1228.
- **Worktrees:** `image-0.0.116` (the image chain, see above), `RUY-1421`, two `.claude/worktrees/*` design pads (not mine). D: about 150 GB free, F: about 50 GB before the chain.
- **Owner decisions open (unchanged):** upgrade the Paper Plane server to 0.38.0; WSL vhdx off the USB drive (RUY-957); kill old `python3.exe -` stubs and `worktree-done.ps1 -Leftovers -Remove` for RUY-1531 / RUY-1581 (classifier denies the lead).

## Concerns (ranked)
1. The first VM run of the `ruyaos` installation (composefs read-only, SELinux lib_t, override reach, h.2) is the long pole of the ROM Manager's path to the console; expect fix tickets.
2. Weekly plan 71 % (resets 2026-12-11 18:00 UTC): two lanes at most, no spikes.
3. A full gate costs about 26 min (VM check lint 9 min); gates flake under WSL load (RUY-1637, 1628, 682, 1576: run the gate again before reverting a merge that touches no shell code). Root `CLAUDE.md` about 10.9 KB (budget 10).

## Process in lead-80
- Create tickets with real newlines in `description` (literal `\n` hides the `## Acceptance criteria` header: the Ready move needs `override=`).
- Build an image from its own worktree (`git checkout --detach <commit>` in `image-0.0.116`) so `main` keeps taking merges; builders and gates run alongside, but the WSL build loads the machine and flakes shell tests.
- Merge-gate on a branch cut before another merge runs the full test (26 min): batch the merges so the gates overlap less.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-10 (lead-80) | 4757005e..HEAD | 8 merged (1653, 1656, 1580, 1644, 1657, 1659, 1660, 1661), 1421 in flight | 0 blocking; 1644 Opus APPROVE; 1 gate flake (rerun green); 6 filed (1657-1662 area) | GREEN 2736 (every gate) | none yet (image 0.0.117 building) |
| 2026-12-10 (lead-79) | d7df59d1..HEAD | 5 merged (1651, 1652, 1642, 1643, 1654), 1646 in review | 1 blocking (1652 conformance case) fixed; 1643 gate faults fixed by round 2 and 4 lead commits; 5 filed | GREEN 2736 | none |
