# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `request_keep_awake` session_idle holds the PC awake; `lead-clock.ps1 -Seen` when the owner writes). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. Context window 400k; a fresh lead starts at about 25 %. **Owner rules now: NO IMAGE BUILD until the owner says so (2026-12-18); focus on the ROM tickets; at least two lanes.** Weekly usage was 4 % on 2026-12-18 evening (resets 2026-12-25 18:00 UTC): check `get_usage` first. Tokens in `D:\dev\paperplane_tokens\ruyaos\`. The two `.claude/agents/ruya-*.md` files still name the old token path `C:\Users\FSYY\.paperplane\` (a hook refused the edit): ask the owner. The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash; on, image 0.0.123, stick 4BC3-B32D with the TorrentZip `.zip`, the `.7z` and the owner's xiso).

## State after lead-101 (Sonnet 5.5, 2026-12-18 evening)

- **On `main`:** RUY-1870 (ROM cards title only), 1853 (kit-check stand-in pad), 1868 (ROM zips: comment, CP437, deflated dirs; the helper journals every problem), 1891 (libretro catalogue script, `revert-check -Mode image-data -Crate`), 1894 (ROM Manager system page card: disc count only), then the docs commit `77f5e6fd` (**ADR-048 A18 "Disc images by signature"** + 04 5.2 card title baseline). Gates were GREEN for 1870, 1853 and 1868+1891; **1894 has no gate run** (merged after it): `push-main.ps1 -DryRun` says whether it runs `test`. **NOT PUSHED (13 commits, `git log origin/main..main`): the next lead pushes first.** `push-main.ps1` ran once and stopped at "dev.ps1 test is not ALL GREEN" (the run was under lane load and only the last 12 lines were kept, so the cause is unknown; the merge gates of the same code were green, so a load flake is likely); the owner then stopped the second run. Run `.\scripts\push-main.ps1 2>&1 | Tee-Object output\push-main.log` on a quiet host and read the log if it fails. **Both builders were stopped at the owner's shutdown:** RUY-1886 has its commit b6231510 but no HANDOFF (see the comment on the ticket), RUY-1885 is In Review at 3d844c0f with no verdict yet (dispatch `ruya-reviewer`).
- **IN FLIGHT (two Opus builders, background agents of lead-101; check `list state=In Progress,In Review`):**
  - **RUY-1885** (scan problems per file, part A: contract GameData1 `ScanResult` 5th arg `problems aa{sv}`, `Problem::reason()`, mock, client, `ImportSession.problems`, A16.12). Worktree `D:\dev\RuyaOS-worktrees\RUY-1855`, branch `t/RUY-1885-scan-problems-per-file`. After its HANDOFF: `ruya-reviewer` (Opus), then RUY-1898 (the sheet's Problems view, Backlog, relates 1885) goes Ready.
  - **RUY-1886** (A18 slice a: the pure signature table and matcher in `ruya-systems`: GameCube, Wii, Saturn, Xbox, Xbox 360 by xdvdfs root file). Worktree `D:\dev\RuyaOS-worktrees\RUY-1876`, branch `t/RUY-1886-signature-matcher`. After merge: RUY-1899 (slice b: helper and mover use `group_signed`, `signature-mismatch`, twins rule incl. FixMatch leaving its own id out) goes Ready.
  - If a builder never reports (a session end drops it): look at the worktree's last commit, send the branch to the reviewer with "verify everything yourself".
- **Worktrees to remove with `scripts\worktree-done.ps1` after merge:** RUY-1740 (merged 1894, free), RUY-1855, RUY-1876 (in use now).

## OWNER PRIORITIES (ROM focus), in order
1. Finish 1885 -> 1898 and 1886 -> 1899. Then RUY-1900 (PS1/PS2/PSP by an ISO9660 lookup: the architect writes the iso9660 A18 row first), 1901 (more CD families, each with a public-spec source), 1902 (CHD decoder spike), 1903 (extension that requires a signature: `.md`, the nine dropped extensions: needs its own amendment).
2. RUY-1871 (allowlist: not-a-game files never staged, count, cleanup; Opus pre-build + Opus review, consent-adjacent), RUY-1873 (ROM Manager Play availability, one rule), RUY-1890 (Systems tab all systems: decide in 04 5.6; simple), RUY-1887 (arcade/DOS/ScummVM design, lead), RUY-1858, 1779, 1865, RUY-1863 (Blocked, needs the owner's art description), RUY-1867 (Backlog until the owner names the archive formats).
3. **Library filters (RUY-934):** design done (04 5.8, 02 1.11). File the builder tickets: (a) shared component, (b) Games/Apps adopt it, (c) per-profile persistence (beside RUY-1879's model), (d) empty result, (e) Search with the on-screen keyboard. Prereqs RUY-1880 (`added`), 1876 (done).
4. **Home redesign (formation RUY-1884):** RUY-1879 (model, complex), 1880..1883 Backlog in that order; each needs a lead review comment (Opus pre-build for the complex ones).
- **When the owner says build the image:** 0.0.124 of `main`, then the VM queue (`RUY-1638` comments of lead-101: `vm-roms-check.sh zips` + `import` + `scan`, `vm-kit-check.sh check` alone then after `vm-platform-check.sh manage`; plus the lead-100 list: vm-romfetch-check art incl. the Disc 1 symlink, vm-session-check display/restart, library cover), Dell update; then on the Dell re-import the owner's `Dragon Ball Z - The Legacy of Goku II (USA).zip` (no problem line) and its xiso once slice b is in.
- **Open owner questions:** Paper Plane 0.38.0 upgrade; Turkish toast copy RUY-1716; RUY-1772; default store hosting RUY-65; the agent files' token path; the **architect audit is DUE** (last in lead-95; lead-101 used the architect only for A18): dispatch `ruya-architect` for a general audit when a session has room.

## Concerns (ranked)
1. Test host load: the full test is 6 min quiet in the gate but 25-40 min under lanes; a red under load: read `output\merge-gate-test.log`, rerun once before reverting (RUY-1892 `join` flake, RUY-1896 `tst_playlibrary` logoShown, `tst_tray_ink` once).
2. After any `git merge` check the exit and `git diff --name-only --diff-filter=U`; no commit on `main` while a gate runs. GitHub `ci` after the lint timeout change is unverified until a push shows green (`gh run list -L 3`).
3. A stray `tst_ruyashell.exe` from a builder's shots run locked a worktree's exe for a reviewer: builders now told to leave none.
4. RUY-1895 (`roms-drive` section 24-40 min under load, near the 1800 s limit): split it.

## Process in lead-101
- Opus pre-build reviews corrected the premise of RUY-1885 (no count was shown anywhere) and RUY-1886 (the owner's Xbox file is an xiso: needs a root-directory lookup; the ticket's XGD2 offset was wrong): keep doing them before any contract or parsing ticket.
- `worktree-reuse.ps1` made four lanes cheap; its `git switch` prints a harmless red NativeCommandError in PowerShell 5.1.
- Architect numbering: ADR-048 already had A17; ask for "the next free A-number" in the brief. Tickets the architect names "new" got fresh ids at filing (1899-1903).
- A design reviewer's "no page builds this line" was wrong (it read the shell only): check a SPEC GAP claim against the app code too.

## Quality signals (one row per lead session; earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-18 (lead-100) | fa3bffa1..85cd600f | 5 merged (1852, 1864, 1799, 1854, 1876) + Home and Library Filters designs | 1854 round 2, 1876 round 2; 14 tickets filed | gates GREEN (3169 QML) | none (image build on hold) |
| 2026-12-18 (lead-101) | 85cd600f..77f5e6fd | 5 merged (1870, 1853, 1868, 1891, 1894) + A18 | 1891 round 2 (guard refused image files in every mode); 11 tickets filed (1894-1903) | gates GREEN (3169 QML), 1894 gate not run | none (image build on hold) |
