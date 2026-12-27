# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, keep-alive, `lead-clock.ps1 -Seen` when the owner writes, `stale-procs.ps1 -Stop` at the start and the handoff). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image **0.0.136** (rollback 0.0.135).

**Owner's rules in force:** ROM work first whenever something can be built, then the redesign (Hub tabs, game library, game page, Home, overlay, Store), saves; controllers beside it. Small follow-ups are fixed in the branch, not filed. Opus for complex builds and reviews. Tell the owner before an update, a restart, sound or keys on the Dell; test as `p5` ("Testuser", no PIN), leave `p1` alone. **No new image until the owner asks for one or it is needed (2026-12-26: "the new image can wait").** Never the Linux jobs beside the full Windows test. The repository is public: private matters are in `output/LEAD-NOTES-116-state.md` only.

## State after lead-116 (Opus 5.6, 2026-12-27)

- **Train 30 is NOT pushed: do this first.** Local main ac6b2187; origin/main is ee42e5a2. The full Windows test is green on exactly this commit (`output/last-green-test.txt`), so commit nothing on main before the push. The owner put the PC to sleep while the two Linux jobs ran: start them again with `bash output/linux-both.sh` (20 to 35 minutes, nothing else heavy beside them), then `scripts\push-main.ps1`, then look at CI.
- After the push, Done with evidence: 2298, 2334, 2302, 2340, 2337 (closes 1795 too), 2346, 2348; and with their open check named, 2297, 2332, 2338, 2328 (short comment: the rule only). 2290, 2329 and 2333 wait for the Dell only.
- After that merge `t/lead-116-notes` (one rule in LEAD.md) and put this text into `docs/LEAD-NOTES.md`.

- **Image 0.0.136 is on the Dell.** Sound (20 restarts), five sleeps and a deliberate panic with record and restart are good. In the VM: 35 of 41, the rest judged or repeated green; `vm-app-check.sh flow` counts only after a hand-driven Hub sequence and does not belong in a queue.
- **New goal: your profile (formation RUY-2357).** The owner decided six points on 2026-12-26 and approved design session 1 on 12-27 (no PIN for name, player name, avatar, colour). ADR-022 amendment "Players" and ADR-069 are in 00; the architect's report is a comment on RUY-74. Notifications: the owner chose the whole look drawn there (RUY-2370, 2368, 2369).
- NVIDIA: the driver is in the image but untested; the gaps are RUY-1674 and RUY-668. The owner was asked for a card to test with.

| Branch, not in main | Where | What it needs |
|---|---|---|
| **RUY-2330 with 2336** drive names on card, page, hero | worktree RUY-2205, t/RUY-2330-drive-names | Round 1 approved. Round 2 (seven small points: in the state file, and the builder got them by message) is committed as fe598b38, tree clean, with tests and translations, but the builder was stopped before its Outcome: which checks ran on it is unknown, and the new shots are missing. Check the seven points against the diff, run its test files, make the shots, a short delta review, then merge |
| **RUY-2339** pads in Input1 (3b) | worktree RUY-2153, t/RUY-2339-pads-in-input1 (350a3f4e) | Reviewed. **Do not push before `vm-input-check.sh match` proves the uniq on an image that has it**; if it is empty, `controller-input.md` and 06 section 5.5 change first |
| **RUY-2353** profile design, docs only | t/RUY-2353-profile-design (4d552213) | Accepted: merge with the next batch, then Done |

## Next, in order
1. The next batch: 2330/2336, 2353. One gate, Linux jobs, push. Run `dev.ps1 docs -NoLinux` before every gate.
2. **ROM:** 2331 (result view and end notice first), 2350 (high: a cut-off rebuild leaves saves in the backup; Opus before and after), 2351, 2352 (must be in before 2303), 56, 57, 2310, 2318, 2324, 2341 to 2345, 2347, 2349.
3. **Controllers:** 2339 (needs an image), 2303 (3d, after 2352), 2335, 2304, 2305, 2314, 418, 419, 2299 last. 2306, 371 and 44 must look at the three hidraw settings again (06 section 5.5).
4. **Profile, when it fits:** 2358 (small), 74, then 2360 with 2128; 2370 is small and free now. Design sessions with the owner: 2354 (avatar style), 2369 (notifications), 2355, 2356.
5. **Hub** 2036, 2037, 2038, 2278, 2287, 2288, 2291, 2295, 2323, 2327; game page 2157, 2156 (with 2102), 2326; Home 2068, 2103, 2077, 2091, 2131, 2132, 2126; overlay 2043 to 2045 with 1055; Store 2178, 2184, 2316; sound 2320. **Saves** 2245 with 2214, 2209 to 2212, 147. `dev.ps1 shots` on main is due.

**Image 0.0.137, when it comes** (`free-space.ps1` first). VM: match (not right before uinput), uinput, check, security, players, startpad, `vm-play-check.sh launch-windows` (2338), `vm-rom-manager-check.sh`, roms drive-eject and drive-door, library installations and playwith, the hand-driven Hub sequence with `vm-app-check.sh flow` (2034). Dell, the owner told first: the logo (2348); the count of `dump-type0-*` names after a restart (17 before); the Xbox adapter plugged in and five sleeps (2333); one real move with the ROM card (2290, 2329); real pulls, also a quick loose plug (2297, 2330); pad latency (2332); radio keys (2328); pads in both runners (2338).

## Questions for the owner (asked; do not repeat as a closing question)
May a child's profile say yes to a game itself (advice: yes, until parental controls)? Who sees a wallpaper from someone's USB drive, and what the picker shows with nobody signed in (both for 2356)? Maker as "Made by" / "Yapımcı" in Information (blocks 2156); controller support in Information only; 2194 hint shade; 1867 archive formats; 2167 LT/RT paging; 1942 shipping ports; 1953 art source; 2142 same id from another maker (advice: refuse); 2215; 1863 ROM Manager art (rejected twice, do not ship); search words of last week on a shared TV; Xbox as default for unknown Windows games.

## Lessons
- **After any edit to a script, `dev.ps1 docs -NoLinux` (5 minutes) before the gate (about an hour).** Three gates of this train were lost to test scripts, two of them to the lead's own last-minute edits; no product fault was behind any.
- `output/merge-gate-test.log` is replaced only when a gate ends. Follow a running one in `shell/build-win/qmltest/*.txt` and `output/green-parts.json`.
- A test that measures a view waits for its layout (`isPolishScheduled(window)`, `waitForPolish`), not only for its state. To prove such a race, go on in the very event the view appears.
- A stand-in reads only files that every section of the script test has.
- This PC has another git first in the PATH (devkitPro): scripts call `$env:ProgramFiles\Git\cmd\git.exe`.
- A merged ticket can stay in In Progress for days (2034): look at that list at the handoff.
- A guard that greps a log for `FAILED` also finds it in the names of passed checks: match the end line.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-26 (lead-115) | train 28..local main | 2290, 2321, 1626 closed | card numbers that could differ from the move (2290); an import message that could be false; the adapter crash (2333) | Windows and both Linux jobs green on cc2a73eb | none (no image) |
| 2026-12-26 to 27 (lead-116) | ee42e5a2..ac6b2187 | 2298, 2334, 2297, 2302, 2328, 2332, 2338, 2340, 2337, 2346, 2348; 2325, 2312, 2313, 2315, 2321, 2034 closed | a held game took a second start's pads (2339); a VM check that failed on a correct build (2339); a twin drive's size cut off (2330) | green on ac6b2187; both Linux jobs still to do | 0.0.136: 35 of 41, the rest judged above |

Process: `docs -NoLinux` before every gate (LEAD.md, on t/lead-116-notes); RUY-2371 makes the gate stop at a red lint. cache-gaps: 51 expired caches, 8.9 M tokens (lead-114: 63, 14 M). Paper Plane cursor: read `changes` from 23214.
