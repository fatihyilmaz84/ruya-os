# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a turn, Monitors of at most 29 min). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The context window is 400k; a fresh lead starts at about 25 %.

## State after lead-87 (Sonnet, 2026-12-13; handed off at 68 % context, owner away all day: "you are the lead, keep going")

- **Review range:** `4013178b..HEAD` of lead-87's merges (lead-86's range was reviewed). **NOT pushed yet:** `push-main.ps1` runs the Fedora CI shell job in WSL (podman), which must not overlap `make-disk` (lead-87 started it by mistake and killed it after 9 min; nothing was disturbed). Run `.\scripts\push-main.ps1` after `CHAIN OK` (the build step took 74 min on the SSD against 173 on the USB drive).
- **Merged this session (all host-tested, all VM pending):** RUY-1704 (toast title budget), **RUY-1390 (the RomsManage door is OPEN; conformance 48/48 in WSL)**, RUY-1712 (named toasts, `lint-toast-titles.ps1`), RUY-1709 + RUY-1711 (a dimmed row shows Back only; the options page goes back when empty). Merge gates green. Filed: RUY-1714 (dev.ps1 stalls: vctip, no watchdog), 1715, 1716 (TR native read, battery on compact), 1717, 1718 (reason line on dimmed Play with), 1719 (dimmed buttons keep A Select).
- **RUY-1678 (vm-platform-check.sh manage) is In Review:** worktree `D:\dev\RuyaOS-worktrees\RUY-1678`, branch `t/RUY-1678-manage-vm-check`, head `e9c8f8b8`. Opus `ruya-reviewer` was dispatched (agent `aa6c65cd57192b126`); its verdict lands on the ticket. APPROVE: merge, `merge-gate.ps1` (main moved since its base, a full test), `worktree-done.ps1`; its VM run is `platform manage` on the image. Builder inbox lines NOT filed yet: the shell does not consume RomsManage `ManageRequested` (a real Delete is never answered; matters for the ROM Manager app, file and plan it); the `platform-manage` host section takes 1-1.5 min (a shared fake-door module would cut it); no shellcheck on the host.
- **The image 0.0.118 is BUILDING** (restarted 16:55 local, from `main` 06acb82a: includes 1390, 1712; NOT 1709/1711/1678): `D:\dev\RuyaOS-worktrees\image-0.0.118`, `scripts/image-chain.sh 0.0.118 oci` detached in WSL; summary `...\image-0.0.118\output\chain\summary.txt` (`CHAIN OK|FAILED`), expect about 4.8 h (build 173 + disk 82 + oci 32 min on the old USB disk; the SSD may be faster). **No test run while the `disk` step runs.** The first attempt died at the end of its build step (podman SIGBUS, F: full).
- **The WSL disk moved to `C:\wsl\ext4.vhdx` (owner, 2026-12-13)**: 93.7 GB after a 75 min compaction on F:; 88 GB of image storage at rest, a build adds about 27 GB; C: had 91 GB free at the start (guard 30). `F:` keeps `RuyaOS-tmp` (the Dell archive). dev-setup.md updated. Moving needs `wsl --shutdown`, and fails while the distro shows `Compacting` in `wsl -l -v`; never run `wsl -l -v` while a move runs (it hangs). RUY-957 got a comment. Worth a ticket: what holds the 88 GB at rest.

## Next, in order
1. Read the RUY-1678 verdict, merge it as above (or round 2 with the same builder).
2. When the chain says `CHAIN OK`: `scripts\vm-queue.ps1` (RUY-1638): `vm-platform-check` `sandbox`, `imageinst`, `romlaunch`, **`manage` (new, 1678: the first VM proof of the open door; if it fails, revert the 1390 merge before anything ships)**; `vm-roms-check policy` and `import`; `duplicate-id`, `restart` (1666), `vm-store-check check`. Comment results on RUY-1638 and each ticket. Then `scripts\free-space.ps1` (prune + compact: a 100 GB trim takes over an hour on USB, should be faster on C:), and the Dell oci update (`scripts/dell-update.sh 0.0.118`). 1709/1711/1678 are not in this image: say so in the comments.
3. Build loop after: RUY-1718/1719 (design follow-ups), RUY-1708 (gear on every game, a design pass first), 1710, 1713 (lupdate `-locations none` for the kit: do it alone, it touches every `.ts`), older inbox needs planning (1669, 1671-1676, 1680-1682, 1693-1695, 1698, 1700, 1701, 1703, 1707, 1714-1717). An architect audit is overdue (not run in lead-83..87).
4. Owner decisions open: upgrade the Paper Plane server to 0.38.0; `worktree-done.ps1 -Leftovers -Remove` (leftover folders `RUY-1531`, `RUY-1581`, the `design-*` worktrees under `.claude\worktrees`); Turkish toast copy read (RUY-1716).

## Concerns (ranked)
1. Nothing merged in lead-83..87 is VM-proven; 1457, 1668, 1673, 1677 are security boundaries and **1390 opens the door** (owner decided 2026-12-13 to ship it in this image; the old order was VM-check first). The batch image is the next job and is overdue.
2. Four builders died at once on a transient `API ENOTFOUND` error (resumed fine with SendMessage; worktrees keep their edits). One 2 h silent `dev.ps1` hang earlier (RUY-1714).
3. `image-chain` prints "at unknown (worktree gitdir not readable in WSL)" for the commit of a worktree made by Git for Windows (RUY-1717).

## Process in lead-87
- A builder's design reviewer found real copy problems (a Turkish percent sign, a title count off by a space): the pair review is worth it on toast and hint changes. A pre-review comment that fixes the shape kept 1712's round 2 small (two blockers). Process: with an image build running, gates and reviews ran fine (the build step is I/O-bound), but a full test must wait while `make-disk` runs; a WSL move needs the distro out of `Compacting`.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-13 (lead-87) | 4013178b..HEAD | 5 merged (1704, 1390, 1712, 1709, 1711); 1678 in review | 2 blocking (1712 AudioPane marker, two stale 02 lines; fixed in round 2), 3 spec gaps (1 applied, 2 filed), 6 inbox tickets filed (1714-1719) | GREEN (gates per merge: 2811 QML, 0 failed) | none; image 0.0.118 building |
