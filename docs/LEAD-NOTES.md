# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, keep-alive, `lead-clock.ps1 -Seen` when the owner writes, `stale-procs.ps1 -Stop` at the start and the handoff). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image **0.0.137** (rollback 0.0.136).

**Owner's rules in force:** ROM work first whenever something can be built, then the redesign (Hub tabs, game library, game page, Home, overlay, Store), saves; controllers beside it. Small follow-ups are fixed in the branch, not filed. Opus for complex builds and reviews. Tell the owner before an update, a restart, a sleep test, sound or keys on the Dell; test as `p5` ("Testuser", no PIN), leave `p1` alone. **No new image until the owner asks for one.** Never the Linux jobs beside the full Windows test. The repository is public: private matters are in `output/LEAD-NOTES-117-state.md` only.

## State after lead-117 (Opus 5.6, 2026-12-28)

- **Train 32 is pushed** (eedca26b, 28 December, lead-118); CI is green and the tickets of trains 31 and 32 are Done. 2417 still needs `launch-windows` on the next image. 2290 waits for one move with the shell's card by an admin.

| Branch, not in main | Where | What it needs |
|---|---|---|
| **RUY-2339** pads in Input1 (3b) | worktree RUY-2153, t/RUY-2339-pads-in-input1 (350a3f4e) | Reviewed. **Do not push before `vm-input-check.sh match` passes in the VM on an image with its code**; 0.0.137 does not have it. If the uniq is empty, `controller-input.md` and 06 section 5.5 change first |

- **Image 0.0.137** (built from 02dbc6fd). VM: 50 of 53. The three: ROM Manager's icon (known, 1863); `rom-manager-check check` pressed no key (the check's own fault, 2418); plain Wine hung on its Mono window (2417, fixed in train 32).
- **Installer (2404), the owner's word:** always ask for the drive, never look inside it, not even when it is empty. ISO tests with one and three drives passed. Images up to 0.0.137 still erase every drive without asking: the owner knows.
- **Extra internal drives as storage:** the owner wants them; ADR-071 and tickets 2384 to 2391 and 2402. The board (2388) is ready for the owner to look at. First the spike 2384.

## Dell, 0.0.137, 28 December
Glass and GPU check PASS; a ROM to the SD card and back, same SHA-1; a removal by switching the USB port off and on, right toasts, game back after 2 s; logo from the first frame; no crash records left in the firmware; pads in both runners 6 of 6 (2338).
Xbox adapter (2333): **solved, ticket Done.** Plugged in while running, five sleeps (0.15 s to wake) and a restart: it stays switched off, no crash. The adapter is still in the Dell.
Open: a loose plug by hand and a pull while a game from the drive runs (2330); radio keys (2328); pad latency with a real pad (2332). The owner's SD card is a ROM location; leave its files alone.

## Next, in order
1. In work (lead-118): 2423, 2349, 2352, 2375, 2376.
2. **Owner, 28 December: then the input tickets (3), then arcade (1887), then PS3 (2424, 2425).** ROM tickets that wait: 57 (a design session), 2341 (reading the focus inside an app), 2372, 2374.
3. **Controllers:** 2339, 2303 (3d, after 2352), 2335, 2304, 2305, 2314, 418, 419, 2299 last. 2306, 371 and 44 look at the three hidraw settings again.
4. **Storage drives:** 2384 (needs the VM), then 2385 to 2391, 2402; 2413 for the installer.
5. **Profile:** 2358 (small), 74, then 2360 with 2128; 2370. Design sessions with the owner: 2354, 2369, 2355, 2356.
6. Small and ready: 2412, 2414 to 2416, 2418, 2421, 2422. Then Hub, game page, Home, overlay, Store and saves as in the list of lead-116 (`git log -p docs/LEAD-NOTES.md`).

**Not filed yet:** `tst_artglow test_store_cards_are_small_covers` flakes under load (wait with `tryVerify` for shadow and colour); `GameHeader.actions` needs a "place" entry (2396); 2391's two-places form drops Cancel; `shell_clients.rs` should tie `QDBusPendingReply<...>` types and `arguments().size()` to the XML; one shared not-dumpable function for five crates (56); the controller installer should reuse the pure part of `installer-disks.py`.

## Questions for the owner (asked; do not repeat as a closing question)
New: sticks are formatted as exFAT only; are other formats wanted (387)? From before: may a child's profile say yes to a game itself; who sees a wallpaper from a USB drive (2356); maker as "Made by" (blocks 2156); controller support in Information only; 2194; 1867; 2167; 1942; 1953; 2142; 2215; 1863 (rejected twice, do not ship); search words on a shared TV; Xbox as default for unknown Windows games.

## Lessons
- Read a log's end line (`FAILED:`), not "PARTIAL PASS" anywhere in it: a red docs check got through that way.
- `lint-duplicates.ps1` also goes red when code gets smaller: `-WriteBaseline`, then commit.
- A Linux-only layout fault of 1 px cost a whole job: a layout test wants some room to spare, not an exact fit.
- An approved branch can still join a gate that waits in the lock: stop the gate, merge, start it again.
- A Dell or VM that somebody used may hold open games: look and ask before a restart.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-27 to 28 (lead-117) | ac6b2187..eedca26b | trains 30 (pushed, Done), 31 (pushed), 32 (ready) | a fixture race that made CI red (56); an import button off the screen at 200 % (2408); an installer that erased every drive (2404); a Windows game that never starts on plain Wine (2417); Settings with one category at 200 % (2318) | green on eedca26b, both Linux jobs and CI green | 0.0.137: 50 of 53, both ISO modes passed; the Dell as above |

Paper Plane cursor: read `changes` from 24317.
