# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `request_keep_awake` session_idle holds the PC awake; `lead-clock.ps1 -Seen` when the owner writes). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. Context window 400k; a fresh lead starts at about 25 %. **Owner rules now: NO IMAGE BUILD until the owner says so (2026-12-18); focus on the ROM tickets; at least two lanes; weekly usage 77 % on 2026-12-18 12:00 UTC, resets 18:00 UTC.** Tokens in `D:\dev\paperplane_tokens\ruyaos\`. The two `.claude/agents/ruya-*.md` files still name the old token path `C:\Users\FSYY\.paperplane\` (a hook refused the edit): ask the owner. The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash; on, 0.0.123, stick 4BC3-B32D with the zip and 7z).

## State after lead-100 (Sonnet 5.5, 2026-12-18)

- **Merged and Done on `main` (NOT pushed; gate running or due):** RUY-1852 (vm-session-check display/restart), RUY-1864 (Hub says "Close app" over an app), RUY-1799 (Library1 `cover` for ROM items: the Dell shows no ROM art until an image carries it). Docs commits: 02 §1.6/04 §6 SPEC GAP texts, **02 §1.10 Home rules**, **04 §5.7 + `docs/design/home/` (canvas "RuyaOS Home" https://claude.ai/artifact/HzokFJaEfYce9iesoK78ig, 40 PNG renders)**. Run `$env:VMT_TIMEOUT=3600; .\scripts\merge-gate.ps1 -Worktree D:\dev\RuyaOS-worktrees\RUY-1799` then `.\scripts\push-main.ps1` if lead-100 could not (check `git log origin/main..main`). Then `scripts\worktree-done.ps1` for RUY-1864 and RUY-1799 (the design worktrees under `.claude\worktrees\` are merged too).
- **In flight (builders running, reports come to the session that dispatched them; a fresh lead must look at the worktrees):** RUY-1854 (`D:\dev\RuyaOS-worktrees\RUY-1854`, branch `t/RUY-1854-romfetch-symlink`, romfetch follows one symlink hop; 1 commit at last look) and RUY-1876 (`...\RUY-1876`, `t/RUY-1876-systems-table`, the whole systems table, 9 commits by group at last look). Dispatch `ruya-reviewer` on each when its HANDOFF arrives (RUY-1876: reviewer spot-checks 10 libretro names), then merge.
- **Ready, not dispatched:** RUY-1868 (**Opus builder**; zip import: ROOT CAUSE PROVEN, the owner's TorrentZip zip has a 22-byte end-record comment `TORRENTZIPPED-83ADAD2A` that the strict `.play.zip` reader refuses; the review comment has the fixture matrix, the `ZipRules` ROM-profile shape and what NOT to relax; round 2 delta by `ruya-reviewer` Opus).

## OWNER PRIORITIES (ROM focus)
1. Merge-gate and push the three merges; owner will say when to build the image (then: build 0.0.124 of main, VM queue incl. romfetch `art`, session `display|restart`, library cover, Dell update, owner checks ROM art and an import).
2. RUY-1868 build; RUY-1885 (show which file and why a scan "problem" is: filed); RUY-1876 review/merge; RUY-1886 (signature resolution of `.iso/.bin/.img/.chd`, the Xbox ISO) and RUY-1887 (arcade/DOS/ScummVM design, lead) are filed Backlog; RUY-1867 stays Backlog until the owner names the archive formats they own (review: rar, tar, xz, gz NO; zstd-in-zip and deflate64 worth an ADR).
3. Other ROM tickets (all carry lead reviews or need them): RUY-1873 (Play enabled only when an app can play), RUY-1871/1872 (needs-system pile), RUY-1870 (no system name on a card), RUY-1858 (Import from USB on the card), RUY-1779, RUY-1853, RUY-1865 (Steam client kind app; edits Library1.xml like 1799 did), RUY-1863 (ROM Manager art, Blocked: the owner rejected two attempts, needs their description).
4. **Home redesign (RUY-932 formation RUY-1884):** rules and canvas done and reviewed by the owner. Tickets RUY-1879 (model, complex, folds RUY-496) , 1880 (`added`), 1881 (rows), 1882 (pin/move/hide + reorder, adds `liftScale` 1.14, `liftRaise` 16 u, `shadowMove` to Theme + 5 glyphs), 1883 (Settings > Home): Backlog and blocked in that order; each needs a lead review comment (and an Opus pre-build review for the complex ones) before Ready. App rows: RUY-1874.
- Open owner questions: Paper Plane 0.38.0 upgrade; Turkish toast copy read (RUY-1716); RUY-1772; default store hosting (RUY-65); the agent files' token path; architect audit last in lead-95 (DUE: dispatch `ruya-architect`).

## Concerns (ranked)
1. Context: lead-100 passed 60 % (79 %) with a long owner conversation (Home refinement, canvas, ROM triage); a fresh lead for the build loop.
2. Full test is slow under load (about 25 min quiet, 75 with three lanes): RUY-1888 (one-section runner, cut the slow VM-lint section). The gate needs a quiet host; three lanes were running in lead-100.
3. Stale `.ts` location offsets after the RUY-1864 merge are cosmetic (the lint runs `-locations none`).
4. After any `git merge` check the exit and `git diff --name-only --diff-filter=U`; no commit on `main` while a gate or an image build runs. Subagent worktrees can hold uncommitted revert-check leftovers: `git status` before merging.

## Process in lead-100
- A Sonnet read-only triage plus an Opus pre-build review plus one SSH look at the Dell found the zip cause in about 15 minutes of agent time; an Opus review is what moved the triage from "import-only" theory to reading the real file's headers. Keep reading the owner's real file first.
- Claude Design: a side session drew the canvas from a 6 KB brief and exported it; the lead merges design branches itself.
- `Set-Content -Encoding utf8` in PowerShell 5.1 writes a BOM: write commit messages with the Write tool.

## Quality signals (one row per lead session; earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-17 (lead-99) | 98e685bd..fa3bffa1 | 4 merged (1855, 1740, 1857, 1856) + 1 desktop fix | 1855 round 2 (2 blocking), 1740 round 2 (1 blocking), 1856 round 2 (wording); about 12 tickets filed | gate GREEN (3162 QML) | 0.0.123: 22 of 23, run 2: 4 PASS, 2 FAIL (1853, 1854) |
| 2026-12-18 (lead-100) | fa3bffa1..HEAD | 3 merged (1852, 1864, 1799) + Home design | 0 CHANGES_REQUESTED; 1 doc fix; 10 tickets filed (1878, 1879-1883, 1885-1889) | builders green at their commits; gate: see git log | none (image build on hold) |
