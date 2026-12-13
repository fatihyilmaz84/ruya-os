# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a turn, Monitors of at most 29 min). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The context window is 400k; a fresh lead starts at about 25 %.

## State after lead-86 (Sonnet, 2026-12-13; stopped at the owner's request, about 35 % context)

- **Review range:** `f369585b..HEAD` (lead-85's range was reviewed). Pushed at the end of lead-86.
- **Owner, 2026-12-13: stop after RUY-1705; no new tickets tonight** (the lines under "Inbox lines" are NOT filed: ask the owner, or file them as the owner says). The batch image is the next job (owner, 2026-12-12: night = building, the next day = image).
- **Merged this session (host-tested, all VM pending, still NO image since lead-83):** RUY-1684 (PW-3c: gear and options page for 2+ installations and `.play`; `GameOptions.has`, `PlayWithSource`, `InstallationChoice`; Compatibility moved onto the page), RUY-1706 (Store by system: `A` Open, Page.qml title elision, `Store.catalogueRead` loading state), RUY-1699 (ruya-session timing test no longer machine-speed bound), RUY-1705 (`!st.started` guard on both launch-finished handlers). Merge gates green (last: RUY-1705's, full test). Also `0b73701c` (the keep-alive rule in LEAD.md) and `24503166` (04 5.6 status).
- **RUY-1704 (toast title budget) is APPROVED and NOT merged:** worktree `D:\dev\RuyaOS-worktrees\RUY-1704`, branch `t/RUY-1704-toast-title-budget`, commit `e4100a75` (code review round 2 APPROVE, design delta no blockers; builder's full test green at that commit, it already merges main at 24503166). Merge it, run `merge-gate.ps1` (a full test: lifecycle.rs and the shell changed since), `worktree-done.ps1`. Then add to 04 section 5 the design reviewer's two cosmetic tweaks: "so the state words are whole whenever the words around the name fit (the floor below)", and "'could not start' (15) is within the card limit and over the compact one; the compact card keeps about 6 characters of the name". Six titles still exceed the 15-character limit: they are listed in 04 section 5 and in a comment on RUY-1712 (reword there).
- **RUY-1390 (open the manager door): still approved, NOT merged** (worktree `D:\dev\RuyaOS-worktrees\RUY-1390`, branch `t/RUY-1390-open-door`, commit `b78e5d69`). The owner asked whether the ROM manager would be in the next build: as planned, the app ships but the OS refuses its calls without 1390. **Recommendation given to the owner:** run `scripts/conformance.sh` in WSL (its 15 manager cases never ran), merge 1390 BEFORE the image so `vm-platform-check manage` proves it in the same image; leave it out if conformance fails. **Owner decided, 2026-12-13: include 1390 in the next image** (after `scripts/conformance.sh` passes; if it fails, fix or report it, and ask the owner before leaving 1390 out).

## Next, in order
1. Merge RUY-1704 (above). Run the 1390 conformance (WSL, `--features dev-mock`, `dbus-run-session`), merge 1390 and run its gate, all BEFORE the image build.
2. **Image 0.0.118+ (the batch image, overdue):** `scripts\free-space.ps1` if F: is under 30 GB (D: had 95 GB free at the end); a detached worktree of `main` (Git for Windows), copy `image/bib/config.toml`, `wsl -d FedoraLinux-44 -- bash -lc 'cd /mnt/d/dev/RuyaOS-worktrees/<w> && scripts/image-chain.sh 0.0.118 oci'` in the background with a Monitor of at most 29 min on `output/chain/summary.txt` (`CHAIN OK|FAILED`). 3-5 h. No test runs while `make-disk` runs.
3. VM queue (`scripts\vm-queue.ps1`): `vm-platform-check` `sandbox`, `imageinst`, `romlaunch`; `vm-roms-check policy` and `import` (ROM import is host-tested only); `duplicate-id`, `restart` (1666), `vm-store-check check`. Comment results on RUY-1638. Then RUY-1678 after 1390.
4. Build loop after that: RUY-1708 (gear on every game) is now unblocked by 1684 (a design pass first); RUY-1709 (dimmed-row hint rule, plus the PlayWithSource contract text for 04 5.6), 1710, 1711, 1712, 1713 are filed inbox tickets (lead-86); older inbox (1669, 1671-1676, 1680-1682, 1693-1695, 1698, 1700, 1701, 1703, 1707) needs planning. A planned ticket still needs an Opus pre-review for complex ones.
5. Owner decisions open: upgrade the Paper Plane server to 0.38.0; WSL vhdx off the USB drive (RUY-957); `worktree-done.ps1 -Leftovers -Remove` (leftovers: `RUY-1531`, `RUY-1581` folders, `image-0.0.116`, the `design-*` worktrees under `.claude\worktrees`).

## Inbox lines (NOT filed: owner said no new tickets)
- `dev.ps1 qml`/`test` can stall silently for hours before the first build output (seen once in RUY-1705, a bare powershell process, 2 h; cause unknown): a "no output for N minutes" watchdog in dev.ps1.
- `cmake --target update_translations` refreshes only the kit catalogue until `dev.ps1 shell` has made the lupdate json; `--target ruya-shell_lupdate` refreshes the shell one: fix the dependency or one line in PATTERNS "Translations".
- Other load-sensitive timing asserts in `ruya-session` lifecycle.rs tests: `the_sigterm_waits_for_the_save_of_a_registered_app` (< 1 s), `a_slow_scope_listing_does_not_push_the_stop_past_the_deadline`, `a_platform_that_never_answers_holds_the_stop_for_the_deadline_only`.
- 04 spec: the loading-line pattern and the "pages that place `PageTitle` themselves own the same fit" texts from RUY-1706's design review: applied in the lead-86 docs commit unless this line says otherwise.

## Concerns (ranked)
1. Nothing merged in lead-83..86 is VM-proven; 1457, 1668, 1673, 1677 are security boundaries and 1390 opens the door. The batch image is overdue.
2. Four lanes on one PC make gates slow and the full test flaky; one 2 h silent hang (watchdog line above). Images cost 3-5 h on the USB-hosted WSL disk.

## Process in lead-86
- Opus pre-review again rewrote a ticket (1684) into an exact scope: worth it. UX reviewer found nothing blocking on 1684 (a moved row and a reused picker are not a new flow): narrow 4b if it repeats. Process: none beyond the keep-alive rule.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-13 (lead-86) | f369585b..HEAD | 4 merged (1684, 1706, 1699, 1705); 1704 approved after round 2, held; 1390 held | 1 blocking (1704 name collapse, fixed in round 2), 4 spec gaps (3 applied, 1 rejected); 5 inbox tickets filed (1709-1713) | GREEN (gates run per merge) | none |
