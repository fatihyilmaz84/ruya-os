# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations. Context window 400k; a fresh lead starts at about 25 %. Weekly usage 6 % on 2026-12-19 (resets 12-25 18:00 UTC). The two `.claude/agents/ruya-*.md` files still name the old token path `C:\Users\FSYY\.paperplane\` (a hook refused the edit): ask the owner. The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash; image 0.0.123, the stick 4BC3-B32D holds the TorrentZip `.zip`, a `.7z` and the owner's xiso).

**OWNER RULES NOW (2026-12-19):** the image-build hold is LIFTED: **the next lead builds the new image with all tickets so far** (0.0.124 of `main`: `scripts/image-chain.sh 0.0.124 oci`, then the VM queue, then `dell-update.sh`; build it once the in-flight batch below is merged: one image per batch). Keep the ROM tickets first, at least two lanes, keep the session alive.

## State after lead-102 (Sonnet 5.5, 2026-12-19)

- **Pushed at the start** (17c3ad7c, Linux CI job PASSED 3169). Merged since, all gates GREEN: RUY-1885 (ScanProblem per file, ImportSession.problems), 1886 (A18 slice a: signature matcher in ruya-systems), 1890 (Systems tab lists every system). Docs commits: A19 (iso9660) and A20 (allowlist), 04/02 Library-filter decisions, A21 + ADR-058 + ADR-059 (architect audit). **11+ commits not pushed:** run `.\scripts\push-main.ps1 2>&1 | Tee-Object output\push-main.log` (it runs for 30-60 min: full test, then the WSL job; look at the log, do not start a second test).
- **IN FLIGHT (Sonnet builders, background agents of lead-102; they may have been dropped at a session end: look at each worktree's last commit and the ticket):**
  - RUY-1898 (import sheet Problems view + RUY-1904 mock) in `D:\dev\RuyaOS-worktrees\RUY-1855`, branch `t/RUY-1898-problems-view`; UI diff: `ruya-reviewer` + `ruya-design-reviewer`.
  - RUY-1907 (ROM Manager count + "Remove all", A20.8) in `...\RUY-1907`, branch `t/RUY-1907-needs-system-count-and-remove`; Opus reviewer (confirm copy).
  - RUY-1911 (A18 b1: twins rule, FixMatch `of_except`) in `...\RUY-1740`, branch `t/RUY-1911-twins-fixmatch`.
  - Each: HANDOFF -> `ruya-reviewer` (Opus) -> merge (`git merge --no-ff`, check exit) -> one gate for the batch -> Done -> `worktree-done.ps1`. A merge conflict in 03 line 244 (36 KB): a token-level three-way merge worked (`git merge-file` over one token per line, then rejoin).
- **Order of the ROM chain:** 1911 -> **RUY-1809** (mover.rs split, Ready, ADR-056.5) -> **RUY-1899** (b2: helper and mover use `group_signed`; the Opus pre-build review is on the ticket, set it Ready after 1809) -> **RUY-1871** (A20 part a, Opus) -> RUY-1918 (A21 contract, Opus) -> RUY-1900 (A19 iso9660), 1901, 1903 (table rows, Sonnet). Library filters: **RUY-1912 (a, Ready, Opus)** -> 1913 (b, needs RUY-1880 `added`) -> 1915, 1916 -> 1914 (needs RUY-1879). Ready and small: RUY-1921 (lint-adr-refs), 1922 (ArchiveKind), 1898 (in flight). RUY-1919 (ADR-058 fixtures, absorbs 1888/1895/1917), 1920 (ADR-059 specs by line, run between ROM batches), RUY-1811 and 1726 (Backlog, make Ready). Do NOT run RUY-1873 (Play availability): the architect still has to decide whether the read comes from a new ruya-platform -> Library1 edge or a shell-answered request (the question was sent to the architect agent after its report; ask `ruya-architect` again). RUY-1872, 1887, 1858, 1779, 1865 as before.
- **Open owner questions:** RUY-1906 (a loose `.chd`: needs a system with the `MComprHD` magic [recommended, A20 is written so], or not a game); Paper Plane 0.38.0 upgrade; Turkish toast copy RUY-1716; RUY-1772; default store hosting RUY-65; the agent files' token path. **5a roadmap status** is not recorded in 00 section 6 (architect finding): record it.
- **When the image is built, VM queue** (comments on RUY-1638): `vm-roms-check.sh scan` (RUY-1885's encrypted zip: files=13, problems=1), `zips`, `import`, `vm-kit-check.sh check`, plus the lead-100 list (vm-romfetch-check art, vm-session-check display/restart, library cover); on the Dell re-import the owner's `Dragon Ball Z - The Legacy of Goku II (USA).zip` (no problem line); the xiso lands in `xbox` only after RUY-1899.

## Concerns (ranked)
1. Gate time: the full test is 6 min quiet but 35+ under lanes; `lint-vm-checks` alone 25 min; a `platform manage` fixture flaked once (re-run alone green): read `output\merge-gate-test.log`, re-run the failing step once before reverting; ADR-058 / RUY-1919 is the fix.
2. mover.rs is 2327 lines and RUY-1899 adds to it: RUY-1809 first (architect).
3. Spec lines of 36 KB conflict on every ROM ticket (ADR-059, RUY-1920).
4. After any `git merge` check the exit and `git diff --name-only --diff-filter=U`; no commit on `main` while a gate runs. GitHub `ci` of 17c3ad7c was `in_progress` when last looked: `gh run list -L 3`.

## Process in lead-102
- **A PowerShell tool background run of push-main looks idle** (output only at the end: `| Select-Object -Last` buffers) and my process search missed it: I started a second full test for nothing and slowed the host. Next time: run `push-main.ps1 *> output\push-main.log` (log visible) and read the log before concluding anything.
- Opus pre-build reviews again caught real problems (RUY-1873: needs a bus-edge decision; RUY-1899: wrong fd claim, missing read paths, a nonexistent vm-check-map.json, split).
- Process: none enforced yet; the architect's checks (lint-spec-lines, lint-adr-refs, short-wait lint, commit-msg area, add `apps` to CLAUDE.md's areas) are in tickets RUY-1920, 1921, 1919.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-18 (lead-101) | 85cd600f..77f5e6fd | 5 merged (1870, 1853, 1868, 1891, 1894) + A18 | 1891 round 2; 11 tickets filed | gates GREEN (3169 QML) | none |
| 2026-12-19 (lead-102) | 77f5e6fd..HEAD | 3 merged (1885, 1886, 1890) + A19-A21, ADR-058/059; 3 builders in flight | 0 blocking; 1 doc fix (ScanProblem file ""); 1 gate flake; 22 tickets filed (1906-1922) | gates GREEN | none (build now allowed) |
