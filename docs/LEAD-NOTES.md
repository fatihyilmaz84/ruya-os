# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `request_keep_awake` session_idle holds the PC awake). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The context window is 400k; a fresh lead starts at about 25 %. **The owner asked for ROM and kit tickets first and at least two lanes always; usage rule: at 70 % weekly run one lane, no spikes (resets 2026-12-18 18:00 UTC; it was 69 % at 2026-12-17 midday).**

## State after lead-97 (Sonnet 5.5, 2026-12-17; one long session)

- **All lanes are merged and the worktrees removed.** `main` = `544cf413` (merge of RUY-1835) plus this note, **gate GREEN** (3124 QML, 0 failed); `origin/main` = `87165c4d` (pushed with a green full test and the Linux CI job). First thing to do: `$env:VMT_TIMEOUT=3600; .\scripts\push-main.ps1` (it runs its own full test; no other full test beside it).
- **Merged and Done this session:** RUY-1826 (OpenArt answers `ah`), 1551 (ADR-052 ScopeGone), 1828 (kit-check fixes), 1816 (Library1 `system:<id>` + `origin`), 1823 (AppArt fitted narrow pictures), 1798 (C1: Roms.OpenRomArt), 1833 (adopt_listed thaws an orphan), 1831 (`ViewFd`), 1838 (`vm-session-check.sh frozen-adopt`), 1834 (C2: RomsManage.OpenArt + DeleteArtwork), 1835 (`# resets-home:` queue header).
- **Next lanes, in order (ROM and kit first):** RUY-1844 (kit mock MaxPage helper, simple, unblocked), RUY-1842 (ROM Manager "Delete downloaded artwork" row; read RUY-1594 first, it names the same dialog), RUY-1799 -> 1800 (kit image path: the 40-cover rate problem needs an art-token cache design first: Opus pre-build look), RUY-1830 (PadDevices unopenable pad1 is a conflict; Opus look at spec A3.3), RUY-1829 (Restart policy for bus-name units), A17 chain RUY-1817 (hard: Opus + API review) -> 1818..1820, ADR-056 moves RUY-1808/1809/1810, RUY-1806, RUY-1786, RUY-1841 (mock DeliverCover bytes; `arg` after `identify_caller`), RUY-1843 (VM proof of the orphan thaw, bare-user approach), RUY-1845 (queue lint follow-ups), RUY-1832 + 1837 (test-vm-checks load; print each section's name as it finishes; `VMT_SECTION=<name>` already runs one section), RUY-1836, 1840, 1811, 1726, 1812, 1813, 1821, 1822, 1824. Each needs a `## Acceptance criteria` section before `update state=Ready` works (the tool blocks otherwise; use real newlines in `description`).
- **Image and VM queue (do this soon: "one image per batch"; the whole batch above is unproven on Linux):** build an image of main (`image-chain.sh`), run the queue. Pending checks: `vm-roms-check.sh art` AND `check` (SELinux enforcing), `vm-platform-check.sh roms art`, then `manage` (it EMPTIES /var/lib/ruyaos/romart: run it after the other roms/art checks), `vm-session-check.sh restart`, `frozen-kill`, `frozen-adopt`, `vm-kit-check.sh check` (carries `# resets-home:`) then `vm-rom-manager-check.sh play`, `vm-romfetch-check.sh art`; `vm-input-check.sh fallback` LAST. Image 0.0.121 failed 8 of 33 (RUY-1825 tracks; most are fixed on main now). Still open: RUY-1829, inputd kill -9 restart time, `roms-check check` "a kept table was fetched again" (uninvestigated), the product question "should the Hub close when the game under it exits and player 1's controller is gone?". **Dell: NOT updated** (allowed without asking; after the next image; report `Dell: ...`; `vm-roms-check.sh art/check` empties romart).
- **Owner questions open:** Paper Plane 0.38.0 upgrade; Turkish toast copy read (RUY-1716); RUY-1772. Architect audit last in lead-95 (next about lead-100).

## Concerns (ranked)
1. A green full test needs a quiet host: lanes running full tests together make VM-check sections hang or flake (RUY-727, 1832, 1697: `image-installation` 1800 s limit, `platform-manage` fixtures). Use `VMT_TIMEOUT=3600`; a section that passes alone (`VMT_SECTION=<name>`) is load, not a bug. Run a gate with no other full test running. The stale `python3 -` (PID 83444) was killed at the owner's request on 2026-12-17; its cause is open on RUY-727.
2. Linux-only code is unproven until the image run above.
3. After any `git merge` check the exit and `git diff --name-only --diff-filter=U`; no commit on `main` while a gate runs.
4. Full tests crash rarely (0xC0000005 in Qt Multimedia).

## Process in lead-97
- Opus read-only pre-build agents and the reviewers' round-2 delta checks found real bugs (wrong ticket premises; a splash reserve; a mock that served needs-system entries; a console left locked by a refactor). Keep both.
- A merged worktree is reused for the next ticket with `worktree-reuse.ps1 -Worktree <old> -Branch <new>` (the folder name stays old); `worktree-done.ps1` frees the disk. A subagent hand-back arrives only in the session that started it.
- `start_session` is refused on an automated turn (monitor and agent notifications); it works on a turn the owner started.

## Quality signals (one row per lead session; earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-16 (lead-95) | 4a299cef..1c4f94b7 | 2 merged (1801, 1797), audit: ADR-056, 057, A17 | 0 CHANGES_REQUESTED; 4 real VM bugs found; about 20 tickets filed (1808-1829) | GREEN x2 (1797 full 3096) | 0.0.121: 25 of 33 PASS, 5 real failures filed |
| 2026-12-17 (lead-97) | 1c4f94b7..544cf413 | 11 merged (1826, 1551, 1828, 1816, 1823, 1798, 1833, 1831, 1838, 1834, 1835) | 7 CHANGES_REQUESTED rounds (1823 x3, 1798, 1838, 1834 docs, 1551/1816 earlier); about 18 tickets filed (1830-1845); 1798 split (1834) | GREEN x5 (3124 QML); two earlier gates RED on host load only | none run |

**Decisions waiting for the lead (not owner-level):** RUY-1772; the "controller gone Hub" question above.
