# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up merged worktrees with `scripts\worktree-done.ps1` or reuse them with `scripts\worktree-reuse.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-84 (Sonnet, 2026-12-12; owner away, "keep going"; ended at about 58 % context)

- **Review range:** `a35a6557..HEAD`. Pushed by the end of lead-84 unless the line below says otherwise.
- **Merged this session (all VM pending, NO image built yet):** RUY-1677 (real GameData1 manage backend, door closed), RUY-1673 (admission checks `[Instance] runtime-extensions`), RUY-1415 (PW-3a: gear, game options page, Play-with picker; 2 rounds), RUY-1692 (QML waits on thread-backed work get a 60 s cap). Merge gates green after each (last full test on `main`: 2736 passed, 0 failed). RUY-1670 cancelled (folded into 1390). `04` §5.6 got the built Play-with copy.
- **RUY-1390 (M2b-2, open the manager door): BUILT AND APPROVED, NOT MERGED.** Worktree `D:\dev\RuyaOS-worktrees\RUY-1390`, branch `t/RUY-1390-open-door`, commit `b78e5d69`, In Review; `ruya-reviewer` (Opus) APPROVE, `ruya-api-reviewer` no blocking; merges clean with main. **Do not merge before the batch image is green** (merge gate is an image, see next); after the merge run `scripts/conformance.sh` (its 15 new manager cases never ran against the mock; WSL: `--features dev-mock`, `dbus-run-session`). Follow-ups filed: 1700, 1701, 1420 comment.
- **Next, in order:** (1) 1390 waits (above). (2) **ONE image of `main`** (1457, 1666, 1667, 1668, 1677, 1673, 1415; not 1390, which is unmerged): `scripts\free-space.ps1` first (F: had 16.6 GB free, guard 30 GiB; compacts WSL, about 2 h), then the VM queue from the new worktree: `vm-platform-check` `sandbox`, `imageinst` (1673's shadow case expects refusal on runtime-extensions; **log the raw `runtime-extensions` value: if the real manager app's console launch mounts a Locale/codec extension the image does not deploy at the recorded commit, the door refuses the real app**), `romlaunch`; `vm-roms-check policy`; re-run `duplicate-id`, `restart` (1666 proof), `vm-store-check check`. Comment results on RUY-1638. (3) then merge 1390 and run conformance, then RUY-1678 (`vm-platform-check.sh manage`, text fixed in its comment) on the next image: the door is proven only then. Also file 1687-1701 into the plan. (4) RUY-1683 (PW-3b Play for ROM), 1684, 1685; RUY-1416, 1492, 1367, 1679, 1662 later; RUY-1635 settle before 1390's tag commit if not already.
- **Filed this session (inbox, Backlog, plan them):** 1687 (job view keys by (service, id)), 1688 (dedupe vm-roms-check asserts), 1689 (wire-level GameDataClient test), 1690 (shared signal-follow helper), 1691 (`update_translations` target does not refresh the shell `.ts` in a fresh worktree), 1693 (picker polish), 1694 (one picker-sheet component), 1695 (shared QML wait cap / lint), 1697 (platform-sandbox section over its 1800 s limit under load), 1698 (tst_sounds flake), 1699 (ruya-session timing test flake); 1686 = app-extensions check. Older inbox from lead-83 (1669, 1671-1676, 1680, 1681, 1682) is still unplanned.
- **Owner decisions open (unchanged):** upgrade the Paper Plane server to 0.38.0; WSL vhdx off the USB drive (RUY-957: F: is slow and fills); `worktree-done.ps1 -Leftovers -Remove`; leftover worktrees under `D:\dev\RuyaOS\.claude\worktrees\` (design-*) and `D:\dev\RuyaOS-worktrees\image-0.0.116`.

## Concerns (ranked)
1. Nothing merged in lead-83/84 is VM-proven; 1457, 1668, 1673, 1677 are security boundaries and 1390 opens the door. The batch image is overdue.
2. **A runaway `ro-self-test-*\...\dev.ps1 test` chain (the website project RO's self-test, not RuyaOS) spawned 90+ PowerShell processes that starved the CPU and made three full builder runs red.** The owner allowed killing them; they were stopped (loop kill, none respawned in 4 s). If load flakes reappear, look for it again (`Get-CimInstance Win32_Process | ? CommandLine -match ro-self-test`) and tell the owner; the fix belongs in that project.
3. Image build cost: about 5 h per image on the USB-hosted WSL disk; F: is nearly full.

## Process in lead-84
- An agent that says "waiting on its own background work" for 30+ minutes: send a deadline (worked on the 1677 reviewer); a builder silent for 3 h: send a status ping (1673 resumed at once).
- The Opus pre-review of 1390 rewrote its stale description before dispatch (the old Needs and Scope contradicted the comments): always rewrite the description, not only add a comment.
- Reading `formation` output costs 6k tokens (Done list): use `list` with a state filter instead.
- Process: none beyond the above.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-12 (lead-84) | a35a6557..HEAD | 4 merged (1677, 1673, 1415 in 2 rounds, 1692); 1390 approved, held for the image | 1 blocking (flaky test, fixed in round 2), 0 in 1677/1673; 4 spec gaps (1 doc commit); 14 inbox filed | GREEN (gates after 1677, 1692, 1673, 1415: 2736 passed 0 failed) | none |
| 2026-12-11 (lead-83) | 48f477ac..HEAD | 6 merged; 3 in flight at the shutdown | 0 blocking in 5 reviews; 15 tickets filed; ADR (m) | GREEN | none |
