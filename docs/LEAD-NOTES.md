# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `request_keep_awake` session_idle holds the PC awake; `lead-clock.ps1 -Seen` when the owner writes). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. Context window 400k; a fresh lead starts at about 25 %. **Owner rules now: NO IMAGE BUILD until the owner says so (2026-12-18); focus on the ROM tickets; at least two lanes.** Weekly usage was 77 % on 2026-12-18 (resets 18:00 UTC): check `get_usage` first. Tokens in `D:\dev\paperplane_tokens\ruyaos\`. The two `.claude/agents/ruya-*.md` files still name the old token path `C:\Users\FSYY\.paperplane\` (a hook refused the edit): ask the owner. The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash; on, image 0.0.123, stick 4BC3-B32D with the TorrentZip `.zip` and the `.7z`).

## State after lead-100 (Sonnet 5.5, 2026-12-18)

- **On `main` and pushed (check `git log origin/main..main`; the last push of lead-100 carries everything below):** RUY-1852, 1864, 1799, **1876** (systems.toml 118 systems, `shared_extensions`, picker lists all), **1854** (romfetch follows one symlink hop, one 120 s deadline per request), the Home rules (02 §1.10, canvas `docs/design/home/`, 04 §5.7), the **Library Filters design** (canvas https://claude.ai/artifact/TDdaSmkyuertsbopwKxbH3, `docs/design/library-filters/`, 04 §5.8, 02 §1.11 aligned to **Search + two buttons Filter / Sort & view**), the CI `lint` job timeout 5 -> 30 min (the VM check lint outgrew it; RUY-1888 shortens it). Merge gate GREEN (one run red on a load flake in the `join` fixture, RUY-1892, rerun green).
- **No builder or design session is running.** Worktrees to remove with `scripts\worktree-done.ps1`: RUY-1876, RUY-1854, RUY-1740, RUY-1855, RUY-1856 (D:\dev\RuyaOS-worktrees), design worktrees under `.claude\worktrees\` (design-home, design-filters: merged).
- **Ready, not dispatched:** RUY-1868 (**Opus builder**; zip import: the owner's zip has a 22-byte end-record comment `TORRENTZIPPED-83ADAD2A` the strict `.play.zip` reader refuses; the ticket's review comment has the fixture matrix, the `ZipRules` ROM profile and what NOT to relax; Opus `ruya-reviewer`).

## OWNER PRIORITIES (ROM focus)
1. **Dispatch RUY-1868.** Then RUY-1885 (which file and why a scan "problem"), RUY-1886 (signature check for `.iso/.bin/.img/.chd`, the Xbox ISO, `.md` as Mega Drive, and restoring the 9 extensions dropped from the table: wad vpk 3ds vb jar crt pak po prc), RUY-1887 (arcade/DOS/ScummVM design, lead), RUY-1890 (Systems tab all-systems view), RUY-1891 (catalogue refresh script). RUY-1867 stays Backlog until the owner names the archive formats they own.
2. Other ROM tickets: RUY-1873, 1871/1872, 1870, 1858, 1779, 1853, 1865 (edits Library1.xml), RUY-1863 (Blocked, needs the owner's description of the art).
3. **Library filters (RUY-934):** design done. File the builder tickets from 04 §5.8 and 02 §1.11: (a) shared filter/sort/search component (chip bar, two sheets, data-driven groups), (b) Games and Apps adopt it (sorts `last_played`/title/`added`, three card sizes in `ArtGrid`, Source and System groups), (c) per-profile per-page persistence (next to RUY-1879's model), (d) empty result, (e) Search with the on-screen keyboard. Update RUY-934's description decisions 2 and 3 to the two buttons plus Search (a comment on it says so). Prereqs: RUY-1880 (`added`), RUY-1876 (done).
4. **Home redesign (formation RUY-1884):** tickets RUY-1879 (model, complex, folds RUY-496), 1880, 1881, 1882, 1883 are Backlog and blocked in that order; each needs a lead review comment (Opus pre-build review for the complex ones) before Ready.
- **When the owner says build the image:** 0.0.124 of main, then the VM queue (vm-romfetch-check art incl. the Disc 1 symlink, vm-session-check display/restart, library cover, the table loading in ruya-gamedata), Dell update, owner checks ROM art and a USB import.
- Open owner questions: Paper Plane 0.38.0 upgrade; Turkish toast copy RUY-1716; RUY-1772; default store hosting RUY-65; the agent files' token path; the **architect audit is DUE** (last in lead-95): dispatch `ruya-architect` when weekly usage is under 70 %.

## Concerns (ranked)
1. Test host load: the full test takes 25 min quiet, over an hour with lanes; the VM-check lint section is the cost (RUY-1888 one-section runner). A red `VM check lint` under load: read `output\merge-gate-test.log`, rerun once on a quiet host before reverting (RUY-1892 is the `join` fixture flake).
2. After any `git merge` check the exit and `git diff --name-only --diff-filter=U`; no commit on `main` while a gate or image build runs. GitHub `ci` after the lint timeout change is unverified until the next push shows green (`gh run list -L 3`).
3. A stale `ruya-contract-test` artifact in the shared cargo target dir pointed at a scratchpad checkout (a builder's report): if `ruya-romfetch --test units` fails with repo_file not found, touch the sources.

## Process in lead-100
- Read the owner's real file first: the zip cause was found by reading its headers on the Dell, after a triage theory was wrong.
- A first-page-only `gh api` listing (91 of 133 repos) hid 4 systems and broke a spec list; tell builders to paginate (`--paginate`) and have the reviewer re-check against the full listing.
- Claude Design: a side session draws a canvas from a 6 KB brief; the owner reviews it and may redirect it directly; the lead merges its branch and aligns 02 to the final 04 section.
- `Set-Content -Encoding utf8` in PowerShell 5.1 writes a BOM: write commit messages with the Write tool. Filter `dev.ps1 docs` output with `Select-String "ALL GREEN|FAIL"`.

## Quality signals (one row per lead session; earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-17 (lead-99) | 98e685bd..fa3bffa1 | 4 merged (1855, 1740, 1857, 1856) + 1 desktop fix | 1855 round 2 (2 blocking), 1740 round 2 (1 blocking), 1856 round 2 (wording); about 12 tickets filed | gate GREEN (3162 QML) | 0.0.123: 22 of 23, run 2: 4 PASS, 2 FAIL (1853, 1854) |
| 2026-12-18 (lead-100) | fa3bffa1..HEAD | 5 merged (1852, 1864, 1799, 1854, 1876) + Home and Library Filters designs | 1854 round 2 (240 s worst case), 1876 round 2 (truncated catalogue, 9 risky extensions); 14 tickets filed (1878-1892) | gates GREEN (3169 QML; one load flake rerun green) | none (image build on hold) |
