# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a turn, Monitors of at most 29 min; the app's `request_keep_awake` session_idle also holds the PC awake: the PC slept twice in lead-95). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The context window is 400k; a fresh lead starts at about 25 %.

## State after lead-95 (Sonnet 5.5, 2026-12-16; handed off at 63 % context)

- **Review range:** `4a299cef..HEAD` for the next lead (push first: `.\scripts\push-main.ps1`). Merged in lead-95: **RUY-1801** (kit_ui routing tests; Done). Docs commits: ADR-056 and ADR-057 (architect audit lead-95), then ADR-048 A17 (the per-system default app, RUY-1765, Done) plus the planned 04 text for fitted narrow art (RUY-1823), app glyphs follow seat 1's pad (RUY-1806) and the dimmed Done key (RUY-1786).
- **RUY-1797 (ROM art fetch) is APPROVED and NOT merged:** branch `t/RUY-1797-rom-art-fetch` (1794389f), worktree `D:\dev\RuyaOS-worktrees\RUY-1797`. Opus review APPROVE, API review no blockers (Outcome and verdicts on the ticket). Merge it with `git merge --no-ff` once the VM queue below ends (a merge changes scripts the queue is running), then `scripts\merge-gate.ps1 -Worktree ...`, move to Done, `worktree-done.ps1`. The reviewer saw 3 FAILs in the `platform manage` fixture of `test-vm-checks.sh` under load (the diff does not touch it): look if they show on main. The API review's mock/conformance/docs asks are on RUY-1798's comments; the review's script nits are RUY-1824.
- **Image 0.0.121 is built** (main 1d039031, image fc84ef1bc296, qcow2 + oci on F:); it has NO art fetch (1797). The VM queue was started in the background at about 21:10 (`output\vm-queue\summary.txt`, logs per check; the queue command's stdout is `output\vm-queue-run.stdout`): default list plus vm-library image, vm-input check/fallback, vm-kit check, vm-roms check + art, vm-rom-manager play, vm-romfetch check, vm-platform perms/romlaunch/roms/manage. Record each result on its ticket and RUY-1638. Known risk: `vm-kit-check.sh sound` may false-FAIL (matches `sec.pid`; see RUY-1638 comment). Then **update the Dell from the OCI archive** (docs/dev-setup.md; allowed without asking, report `Dell: ...`); `vm-roms-check.sh check` EMPTIES romart (covers fetched again). The lead built this image BEFORE 1797 merged, against the 2026-12-05 "one image per batch" rule, because the architect found ~40 merges of Linux-only code never run on an image; build one more image after 1797/1798 for `vm-romfetch-check.sh art` against the real server (and the multi-disc PSX thumbnail name on the Dell).
- **Dispatch order next:** RUY-1798 (doors; carries the API review's asks: mock delivers a cover, conformance case, doc sentences; DeleteArtwork admin gate with a non-admin test; merge AFTER 1797, both edit A14) -> RUY-1823 (AppArt fits narrow pictures, design reviewer) -> RUY-1799 (cover fill; after 1823) -> RUY-1800. Then the A17 chain: RUY-1816 -> 1817 (hard: Opus builder, Opus pre/post review, API review) -> 1818, 1819, 1820. After 1797 merges: RUY-1808 (Service root), 1809 (mover split), 1810 (lock-order tests) (ADR-056). Scripts: RUY-1811 (vm-check-map, ADR-057), RUY-1726 (door proof ledger, raised to high), 1812, 1813, 1821, 1822, 1824. Small: RUY-1806 and RUY-1786 have their decisions recorded in comments (Ready them after checking acceptance criteria exist), RUY-1814, RUY-1815. RUY-1781 (the app's screens on an image) is lead work after the queue.
- **Roadmap (architect):** phase 5a is not converging: RUY-1740 (import sheet; needs a design session) and RUY-1729 (the 5a exit run) first after the queue; no new ROM Manager lanes before both.
- **Owner questions open:** the Paper Plane 0.38.0 upgrade; the Turkish toast copy read (RUY-1716); RUY-1772.
- **Architect audit done in lead-95** (next one due about lead-100).

## Concerns (ranked)
1. Unverified on Linux until this queue ends: `PosixPadIo`, the emergency reader on the reworked kit PadDevices, `UserAcl`/ProfileSockets ACLs, KitUiWriter, the shell's QtDBus clients, the art store. A red check reopens its ticket.
2. Gates: after any `git merge`, check the exit and `git diff --diff-filter=U` BEFORE the gate or the ticket move. A gate with new code from another merge runs the full test (about 30 min); docs-only difference reuses the builder's green run (about a minute). Do not run a gate or merge while the VM queue runs (timing checks flake).
3. Tell reviewers to work only in their worktree path (one once edited the main checkout during a gate).
4. Kit C++ tests can only be revert-checked through a full `dev.ps1 shell`: RUY-1805. Run `scripts/test-vm-checks.sh` in WSL for every scripts ticket (about 4 min).
5. Full tests crash rarely (0xC0000005 in Qt Multimedia/FFmpeg); at most three lanes plus a gate.

## Process in lead-95
- Opus read-only agents for hard decisions (architect for A17/RUY-1804, a general-purpose Opus advisory for three design calls) kept this context lean; commit their text verbatim after a spot check against the code. Dispatch them before 50 %.
- A run_in_background command that itself backgrounds a process notifies at once: the "completed" is the wrapper, not the build; watch the summary file with a Monitor.

## Quality signals (one row per lead session; earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-16 (lead-94) | 4d4d7780..4a299cef | 5 merged (1788, 1796, 1785, 1794, 1803); nothing in flight | 2 CHANGES_REQUESTED rounds, 3 tickets filed | GREEN x5 | none |
| 2026-12-16 (lead-95) | 4a299cef..HEAD | 1 merged (1801), 1797 approved not merged; audit: ADR-056, 057, A17 | 0 CHANGES_REQUESTED; about 17 tickets filed (1808-1824) | GREEN (1801 docs-only reuse) | image 0.0.121 built; queue running |

**Decisions waiting for the lead (not owner-level):** RUY-1772; RUY-1806 and RUY-1786 are decided (comments), RUY-1799's design call is decided (RUY-1823).
