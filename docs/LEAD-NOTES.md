# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a turn, Monitors of at most 29 min). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The context window is 400k; a fresh lead starts at about 25 %.

## State after lead-89 (Sonnet 5.5, 2026-12-14; the owner was away from 08:58 UTC: ran to the 60 % context mark)

- **Review range:** `17b82187..HEAD` (lead-88's range was reviewed). **Everything is pushed** (HEAD `0ea42671`; Windows full test 2912 passed, Linux CI job PASSED). **GitHub CI of `0ea42671` was still running** when this was written: `gh run list -L 3`, then `gh run view <id> --log-failed` (strip colour codes; grep, never print whole). The `lint` job (VM check lint) had been red since lead-87: RUY-1755 fixed the Linux-only causes (no-op `sleep` shim in the fixture prelude, `LC_ALL=C sort`); if `lint` is still red, the next cause is in `test-vm-checks.sh` on Linux: reproduce in WSL (below).
- **Merged and Done (gates green):** RUY-1724, 1742 (design-export lint), 1722, 1723, 1737, 1744, 1686, 1720, 1755; ADR-048 A16 (import preview), the README for the GitHub page, the Linux-CI flake fix (`Input::mockResetPrepares`), a `ConvertTo-WslPath` fix (`860e961b`). Design session: "Needs a system" row in the import sheet (canvas v`1797236476-1109`, 04 5.6).
- **In flight:** **RUY-1745** (GameData1 Scan/ScanResult/CancelScan/ScanFinished and Import `{scan, systems}`; Opus builder `adc8756d4110e342c`, worktree `D:\dev\RuyaOS-worktrees\RUY-1745`, branch `t/RUY-1745-gamedata-scan`, first commit `4a317414`). If the agent is gone, redispatch an Opus builder from the worktree; then Opus review (security boundary), merge, gate.
- **The VM** (image 0.0.118, `work.qcow2`, QEMU) is **up and clean** (p1 admin signed in; SSH 2222 with the dev key, not plain `ssh`; `output\vm-known_hosts` is stale). Helper v2 and `app-extensions` are NOT on that image: `vm-roms-check.sh scan`/`import` and `vm-platform-check.sh imageinst` (the proof that the door does not lock itself out, RUY-1686) wait for the **next image**.

## Next, in order
1. Watch CI of `0ea42671` (above). Review RUY-1745 when it hands off.
2. **Build the next image** (one per batch; 1722, 1723, 1686 and 1744 are in): `image-chain.sh`, then the VM queue: `imageinst`, `manage`, `scan`, `import`. Answers: does Flatpak omit an empty `runtime-extensions` key (RUY-1758 wording), does the door admit anything, `AccessClosed`/`ManageClosed` reach the shell with the two-argument slot.
3. Tickets unblocked or soon: RUY-1736 (manage confirm card; needs a design read, 04 5.6; Opus review), RUY-1738 (access card and picker: decide `identified`/`missing` in the Entry record, the "needs a system" CountEntries key, recently-played; notes on the ticket), RUY-1741 (after 1738), RUY-1492 (shell import client, after 1745), RUY-1740 (import sheet; three design gaps on the ticket first), RUY-1756 (door knows the action runs; contract change), RUY-1753 (does root's refusal count), RUY-1758, 1759 (sleep-shim sweep), 1746 (token-carrying PreparePads), 1747, 1749, 1751 (one D-Bus codec), 1754 (CloneCD), 1757, 1733/1734, 1725, 1735/1511 (VMT_SECTION does not filter).
4. Owner questions: **the Paper Plane server 0.38.0 upgrade** (the server is on 192.168.178.164, not this PC; I do not know what it needs: ask the owner why and how); the Turkish toast copy read (RUY-1716: strings and a design call on the ticket). Answered: leftover worktrees were removed (one folder `.claude\worktrees\design-import-needs-system-c3ec85` is held by a process: delete by hand later); the ROM Door canvas rendering is "not needed".
5. Architect audit: only a focused one in lead-89; the next full audit is due around lead-93.

## Concerns (ranked)
1. Windows Git Bash hides Linux-only failures of `scripts/test-vm-checks.sh`: any change to it needs `wsl -d FedoraLinux-44 -- bash -lc 'cd /mnt/d/dev/<worktree> && bash scripts/test-vm-checks.sh'` (2-9 min) before merge (RUY-1759).
2. The door's in-sandbox proofs (imageinst, manage, scan) are all `vm pending` until the image: do not call the ROM door "proven".
3. The shell's QtDBus delivery of the two-argument Closed signals is unverified on Linux until a live shell runs on the image.

## Process in lead-89
- Logs written with `Start-Process ... -RedirectStandardOutput` are UTF-16 or UTF-8 depending on the writer: read them with `tr -d '\0\r'` (works for both); a monitor that assumed UTF-16 sat blind on a green gate for an hour. `git worktree add` then `mv` breaks the registration (fixed with `git worktree repair`): name the folder right the first time. A long-line spec conflict (03) resolves with a word-level three-way `git merge-file` (split on spaces, merge, rejoin). `merge-gate.ps1 -Worktree <dir>` reuses the builder's green run; without it a full test runs (now about 5-8 min, not an hour).
- Opus reviews found real defects in four of nine tickets (a failed reply after a profile switch, a staging-filter arm with no test, the shell's own cancel counting as a refusal, a docs claim that `cancelled` means not carried out): keep the Opus review on boundary tickets. The owner said (2026-12-14): the lead decides and does merges of side-session branches; do not ask.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-13 (lead-87) | 4013178b..HEAD | 6 merged (1704, 1390, 1712, 1709, 1711, 1678) | 5 blocking over 3 reviews (all fixed in round 2), 3 spec gaps (1 applied, 2 filed), 10 inbox tickets filed (1714-1723) | GREEN (gates: QML 2817 passed, 0 failed) | image 0.0.118: 18/22 pass; manage partial |
| 2026-12-14 (lead-88, stopped early) | b2b3c449..HEAD | 2 merged (1714, 1719); 1722, 1724 in round 2 | 2 APPROVE, 2 CHANGES_REQUESTED (4 blocking), 1 design review, architect audit (3 ADRs, 8 tickets), 22 tickets filed | GREEN (gate 1719: 2818 passed) | 1722's runs: imageinst 32, duplicate-id 12, store-check 97 |
| 2026-12-14 (lead-89) | 17b82187..HEAD | 9 merged (1724, 1742, 1722, 1723, 1737, 1744, 1686, 1720, 1755) | 5 CHANGES_REQUESTED rounds (6 blocking, all fixed in the next round), 1 API review (no blocking, 7 doc items applied), ADR-048 A16 accepted, 14 tickets filed (1743-1759; 3 duplicates cancelled) | GREEN (gate: 2912 passed, 0 failed; Linux CI job PASSED); GitHub `lint` job was red since lead-87, fixed by 1755 (verify) | `manage` 72 PASS/0 FAIL on 0.0.118 (builder and reviewer); imageinst 32, duplicate-id 12, store-check 97 |
