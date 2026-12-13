# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a turn, Monitors of at most 29 min). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The context window is 400k; a fresh lead starts at about 25 %.

## State after lead-87 (Sonnet, 2026-12-13; handed off at about 80 % context, owner away all day: "you are the lead, keep going")

- **Review range:** `4013178b..HEAD` (lead-86's range was reviewed). Pushed except the last docs commits (see "Next" 1).
- **Merged (host-tested, gates green):** RUY-1704 (toast title budget), **RUY-1390 (the RomsManage door is OPEN; conformance 48/48 in WSL)**, RUY-1712 (named toasts, `lint-toast-titles.ps1`), RUY-1709 + RUY-1711 (a dimmed row shows Back only; the options page goes back when empty), RUY-1678 (`vm-platform-check.sh manage`). Filed: RUY-1714-1723 (see below).
- **Image 0.0.118 is built** (from main 06acb82a: has 1390 and 1712; NOT 1709/1711/1678) and the **Dell runs it** (owner said yes; booted 0.0.118, rollback 0.0.117, only `bootloader-update.service` failed: RUY-24). Archive `F:\RuyaOS-tmp\ruyaos-0.0.118.oci`; qcow2 in `D:\dev\RuyaOS\output\qcow2\disk.qcow2` (and in the worktree `D:\dev\RuyaOS-worktrees\image-0.0.118`, remove that worktree once the VM re-run below is done).
- **VM queue on 0.0.118 (comment on RUY-1638): PASS 18 of 22:** platform sandbox, romlaunch, perms, roms; roms-check check, policy, import, manage; library image, check; session check, display, restart; security; devices system; audio. FAIL: `imageinst` ("cannot install a fake runtime ... GL.default into /var": the RUY-1673 shadow case never ran), `duplicate-id` (cleanup refuses to remove the test remote), `vm-store-check` ("cannot build the test repository"): one ticket **RUY-1722**; `sleep` pass 2 (RUY-1619, unchanged). `platform manage` on the same qcow2: 33 PASS / 25 FAIL, all "sandbox process gone / connect gone": the in-sandbox calls never ran, no refusal was missed: **RUY-1723** (log: `output\vm-platform-check-manage-0118.log`). So **the open door has refusals proven from outside the sandbox only**; its Delete, third-party refusals, restart re-grant and shadow extension are unproven on a VM. 1722 and 1723 should be built (Opus) and re-run before anything else ships; if a real refusal turns out missing, revert the 1390 merge.
- **WSL disk now on `C:\wsl\ext4.vhdx`** (owner, 2026-12-13; the first 0.0.118 attempt died of a full USB drive F: with a podman SIGBUS). Build 74 min, disk 23, oci 17 (was 173/82/32 on USB). `wsl --manage --move` needs `wsl --shutdown` and a distro not `Compacting`; never run `wsl -l -v` during a move. `free-space.ps1` (prune + compact) was started at the end of lead-87 (log `output\free-space-0118b.txt`): check it finished.
- Mistakes to avoid: `push-main.ps1` runs a podman CI job in WSL: never while `make-disk` runs (lead-87 killed one by hand after 9 min). A full test on the host during the build step is fine; during `make-disk` it is not.

## Next, in order
1. Check `free-space` finished (`output\free-space-0118b.txt`, F: and C: free), then `git status`, `.\scripts\push-main.ps1` (the last docs commits are unpushed). Remove the `image-0.0.118` worktree when VM work on it is done.
2. Plan and dispatch RUY-1722, 1723 (Opus builders, a booted VM from the lead: `vm-queue.ps1` against `output\qcow2\disk.qcow2`; ask them to keep the VM up) and RUY-1720 (the shell does not answer `ManageRequested`: ROM Manager Delete is never answered; complex, Opus pre-review). Then RUY-1718/1719 (design follow-ups of the dimmed row), 1708 (gear on every game, a design pass first), 1710, 1713 (lupdate `-locations none` for the kit; do it alone: it touches every `.ts`), 1714 (dev.ps1 stalls: vctip, a no-output watchdog), 1715-1717, 1721. An architect audit is overdue (none in lead-83..87).
3. Next image: batch after 1722/1723/1709/1711 merge (the image includes 1678's script only if built from main after it); `image-chain.sh` from a detached worktree, Monitor on its summary (`PASS build|disk|oci`, `CHAIN OK`).
4. Owner decisions open: upgrade the Paper Plane server to 0.38.0; `worktree-done.ps1 -Leftovers -Remove` (leftover folders `RUY-1531`, `RUY-1581`, the `design-*` worktrees under `.claude\worktrees`); Turkish toast copy read (RUY-1716).

## Concerns (ranked)
1. 1457, 1668, 1673, 1677 are security boundaries and **1390 opens the door**: the VM proof is partial (above). Owner chose to ship it in this image (2026-12-13).
2. Builders die together on a transient `API ENOTFOUND` (resume each with SendMessage; the worktrees keep their edits). A 2 h silent `dev.ps1` hang earlier (RUY-1714).
3. `image-chain` prints "at unknown (worktree gitdir not readable in WSL)" for a worktree made by Git for Windows (RUY-1717).

## Process in lead-87
- A pre-review comment that fixes the shape kept 1712's round 2 to two blockers; the design reviewer found real copy problems (Turkish percent sign, a count off by a space) and a false sentence in 04: keep the pair review on toast and hint changes. With an image build running, gates and reviews ran fine in the build step; a full test must wait while `make-disk` runs.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-13 (lead-87) | 4013178b..HEAD | 6 merged (1704, 1390, 1712, 1709, 1711, 1678) | 5 blocking over 3 reviews (all fixed in round 2), 3 spec gaps (1 applied, 2 filed), 10 inbox tickets filed (1714-1723) | GREEN (gates: QML 2817 passed, 0 failed) | image 0.0.118: 18/22 pass; manage partial |
