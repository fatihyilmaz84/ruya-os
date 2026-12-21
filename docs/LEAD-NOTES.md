# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes; **`stale-procs.ps1 -Stop` at the start and the handoff**; **4b.8 pace and machine load**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations. Context window 400k: lead-108 started at 26 % (the prompt and tools alone) and reached 57 % in about 5 h. Weekly usage 30 % on 2026-12-21 (resets 12-25 18:00 UTC). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image **0.0.126**.

**OWNER RULES (2026-12-19/20):** the RUY-1931 findings first (deps before them), then the ROM service chain; at least two lanes; Opus builders and Opus reviews for complex tickets; review each ticket against main before dispatch; LEAD.md 4b.8 (keep-awake, one full test at a time, check old agents, test-speed lane); **merge trains**: merge every approved non-overlapping branch, ONE gate per batch, bisect only on red. One image per batch after its merges.

## State after lead-108 (Opus 5.5, 2026-12-21)

- **Pushed:** the train (RUY-1939, 1940, 1938 design; gate GREEN, Qt 3246/0) and lead-107's handoff, origin acd5f1a4. Done: 1939, 1940.
- **Second train (lead-108):** 5c2f49a9 (make-disk fix), 609e0313 (RUY-1946), 1a4e44f0 (RUY-1981, the tree-reuse gate is now live), bfb01984 (RUY-1985; one docs conflict in play-packages.md resolved: 1985's "Before the game runs" + 1946's "Ship no game data"). All Done. One train gate (`output\lead108-gate3.log`); its result and the push are below in "First".
- **Image 0.0.126** (main 5c2f49a9): make-disk fixed (bib writes to `/var/tmp/ruyaos-bib/<type>` on WSL ext4, then copies to output/; 23 min, no ENOMEM). VM queue PASS 16/17 (results on RUY-1638): kit, roms ident/scan/import/signature, platform manage/chip8/romlaunch/perms, rom-manager, play rom-door (1939, 1940), library image. FAIL `vm-session-check.sh sleep` scenario 2 = the known RUY-1619 (comment added). Dell updated to 0.0.126 (rollback 0.0.124; bootloader-update.service fails as before = RUY-447, firmware db). Dell: Burnout xiso re-imported, now in `xbox`. free-space.ps1 run.
- **No lanes in flight.** All lead-108 worktrees are merged and removed. RUY-1981 is live: `merge-gate.ps1 -Worktree a,b,c` takes a train, reuses a green run when the merged tree equals the tested tree, and `-DryRun` says which path. VM queue after the next image: `vm-library-check.sh romlink` (RUY-1985; on RUY-1638).

## Decisions in lead-108
- RUY-1946/1973 overlap removed: 1946 made the one `${rom}` sample (`samples/hello-recomp`, chip8 `--rom`); 1973 (now after 1946) makes `vm-play-check.sh rom-door` build from it instead of the inline `rom_pkg` Python, and checks the README how-to's steps 5-7 against the real shell wording.
- RUY-1938 split: RUY-1985 (1938a, Ready, dispatched), RUY-1986 (1938b shell, Backlog, after 1985), RUY-1987 (owner:lead, architect: door-side wait for the launch record, A15.4 amendment, before PW-1b). 1938 Blocked on them.
- RUY-1968 (fixtures in WSL): Opus pre-build review posted, Ready; **dispatch after RUY-1981 merges** (both edit dev.ps1 near Test-VmChecks). It also fixes free-space.ps1's unconditional `wsl --shutdown` during a full test.

## Next, in order
The train gate was GREEN (Qt 3247/0) and lead-108 pushed it with this handoff: check `gh run list -L 3`. Then RUY-1968 (Opus builder; its pre-build review is on the ticket); RUY-1986 (shell, now unblocked; notes from 1985's review on it); RUY-1972 (needs its Opus pre-build review and the Dell step in its Scope first); RUY-1973 (now unblocked); RUY-1979 (CI lint flakes); RUY-1976, 1974, 1975, 1989 (host-lock silent exit, new); RUY-1903, then RUY-1941 (criteria from ADR-048 A23 before Ready); 1918, 1954, 1960, 1901, mover chain 1930, 1943, 1944.

## Owner topics
- RUY-1953 art source (RUY-1956 asks the architect).

## Concerns (ranked)
1. Full tests queue for hours on the host lock (RUY-1946's builder waited 35 min, RUY-1981's 2 h); the VM-check lint is 20-25 min of each run. RUY-1968 is the fix; a waiting run once exited silently at ~60 min (RUY-1989).
2. RUY-1619 sleep freeze reason still wrong on 0.0.126.

## Process in lead-108
- Editing a tracked file on main during a running gate voids its marker: park lead edits in the scratchpad until the gate ends (done once by mistake; reverted within a minute).
- Builders on hosts without a C compiler cannot run the C samples' tests: the reviewer runs them in WSL on an ext4 copy (Linux artifacts out of the worktree's `services\target`). Candidate for RUY-1968's helper.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-20 (lead-107) | a3bb5313..31fd403f | 1962, 1969, 1919a, 1939, 1940 merged (first train); 1938 designed + reviewed; 1981 dispatched | 2 blocking (1919a r1) fixed in r2; 2 gate reds fixed by lead; 7 filed | gates RED x3 then GREEN (Qt 3236/0); train gate not run | not run |
| 2026-12-21 (lead-108) | 31fd403f..HEAD | train gated + pushed; 1946 merged; 1981 r2, 1985 in flight; 1938 split; 1968 reviewed | 2+1 blocking (1946 r1, 1981 r1); 1 overlap fixed before build; 2 filed (1989, 1988 dup) | train gates GREEN x2 (Qt 3246/0, 3247/0) | 0.0.126 PASS 16/17 (sleep = RUY-1619) |
