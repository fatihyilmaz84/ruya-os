# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, keep-alive, `lead-clock.ps1 -Seen` when the owner writes, `stale-procs.ps1 -Stop` at the start and the handoff). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image **0.0.135** plus the sound trial of RUY-2325 under /etc; restarted 2026-12-26 11:32 after a crash; nothing holds it awake now (`systemd-run --unit=lead-keep-awake-6 systemd-inhibit --what=sleep:idle ... sleep 4h`).

**Owner's rules in force:** ROM work first whenever something can be built, then the redesign (Hub tabs, game library, game page, Home, overlay, Store), saves; controllers in the order of RUY-449's outcome. Small follow-ups are fixed in the branch, not filed. Opus for complex builds and reviews. **The owner uses the Dell again:** tell them before an update, a restart, sound or keys; test as `p5` ("Testuser", no PIN), leave `p1` alone. A script that presses keys runs there only when the owner was told and the lead watches (the first run of `dell-glass-check.sh` and `dell-hub-check.sh` with 0.0.135 is still to do). RUY-2217 (Gears) is parked.

## State after lead-115 (Opus 5.6, 2026-12-26)

- **Train 28 is pushed (cc2a73eb), CI green.** Merged after it, in local main: RUY-2321 (Ctrl+Alt+Del and SysRq do nothing), RUY-2290 (Move, AddLocation, RemoveLocation with the console's cards; Windows gate green on the merged tree). `push-main.ps1` was started at the handoff: look whether origin/main has them (train 29) and at CI.
- **The Dell crashed at a wake (2026-12-26 11:30, 0.0.135).** An Xbox Wireless Adapter (045e:02e6) is taken by the Wi-Fi driver `mt76x2u`, which failed at the wake and held it up for 14.7 s; the journal ends 0.15 s later. Very likely, not proven (no panic text was kept). The owner was asked to unplug it. Fix: RUY-2333, urgent.
- **The owner said: no image unless it is needed, keep building.** It is needed before RUY-2302 merges, to close the tickets in review, and to bring RUY-2333 to the Dell. The chain is ready: `bash output/image-136.sh <commit>` (build, Dell archive, VM round of `output/vm136.ps1`; about 2 h, no full test beside it); then `vm-store-check.sh offline` alone (it cuts the VM's network).
- The owner wants slow commands to end sooner: independent checks side by side, no check left out, nothing that overloads the PC (WSL has 8 GB: the two Linux CI jobs one after the other).

| Lane (builder started 11:30 to 11:50) | Where | What it needs |
|---|---|---|
| **RUY-2333** adapter crash, watchdog, panic record | worktree RUY-2076, t/RUY-2333-adapter-wake | Opus review, merge first; Dell: five sleeps with the adapter in, the owner told before |
| **RUY-2329** drive keys on the contract (7b-A) | worktree RUY-2205, t/RUY-2329-drive-keys (on 5ef9ba42) | Opus, security and API review; then RUY-2297 (eject, pull), 2330 (library card), 2331 (result view) |
| **RUY-2302** virtual DualSense, off by default (2a) | worktree RUY-135, t/RUY-2302-virtual-dualsense | Opus review; merges only after `vm-input-check.sh match` is green on an image; then 2332 (motion, touch), 2303 |

If the lanes' lead session is gone, the branch, the ticket's Outcome and `output/last-green-test.txt` of the worktree say how far each is.

**In review, merged, waiting for image 0.0.136 only:** 2312 and 2315 (`vm-store-check.sh`, Dell boot without network), 2313 and 2321 (`vm-input-check.sh uinput`, `match`), 2325 (`vm-audio-check.sh`, `vm-session-check.sh check`; on the Dell remove `/etc/udev/rules.d/71-ruya-sound.rules` first, check `getent group ruya-sound` and `stat -c '%G %n' /dev/snd/*`, then ten starts each on Speakers and HDMI with `output/dell-sound-hdmi.sh`), 2290 (`drive-door`, `manage`, one real Move with the card on the Dell; its builder may still have to move it to In Review). RUY-1626 is Done.

- **Read `output/LEAD-NOTES-114-local.md` and `-115-local.md` first** (not in git, this repository is public).

## Next, in order
1. Train 29 and its CI; review and merge the three lanes (2333 first); **image 0.0.136**, its VM round, then the Dell checks (tell the owner first).
2. **ROM:** 2329, 2297, 2330, 2331, 2298, 56, 57; 2310; 2318; 2324.
3. **Controllers:** 2328 (high; Opus check before the build), 2302, 2332, 2303, 2304, 2305, 2314 (list of tested games), 418, 419, 2299 (`ruya-input`); 2306 needs the architect.
4. **Hub** 2036, 2037, 2038, 2278, 2287, 2288, 2291, 2295, 2323, 2327 (a game without a window says so); game page 2157, 2156 (with 2102), 2326; Home 2068, 2103, 2077, 2091, 2131, 2132, 2126; overlay 2043 to 2045 with 1055; Store 2178, 2184, 2316; sound 2320.
5. **Saves:** 2245 with 2214 (drops the "not built" exception in three places), 2209 to 2212, 147. Also 2264, 2317, 2221, 2193, 2319, 2322. `dev.ps1 shots` on main is due.
6. **Owner's packages:** Zelda 3 starts `start.sh` now, but its old `ruya-rom-exec` calls OpenRom without `max_fds`. A new build, not tried on the console, is `D:\dev\recomp-spike\ruya-port\ruya-rom-exec`; on the Dell p1 got the prepared data, whether it starts is not confirmed. Tomb Raider 1 (GOG) needs DOSBox in its folder (recipe given, not tried). Other old packages with that helper (Sonic 3 spike) may have the same fault. Play Maker (not in this repo): the controller-type field of `play.json` comes first in the RuyaOS format.
7. **With the owner on the Dell:** the evening with real pads (449, 1184), headphones (2325), a controller after waking in a Steam game (786), a profile change with a paused Steam game (2264), the hold on Home.

## Questions for the owner (asked; do not repeat as a closing question)
Maker as "Made by" / "Yapımcı" in Information (blocks 2156); controller support in Information only; 2194 hint shade; 1867 archive formats; 2167 LT/RT paging; 1942 shipping ports; 1953 art source; 2142 same id from another maker (advice: refuse); 2215; 1863 ROM Manager art (rejected twice, do not ship); search words of last week on a shared TV; Xbox as default for unknown Windows games.

## Lessons
- **Look before naming a cause**, and read the time of a log before quoting it.
- A reviewer started before the builder's last commit read files that still changed: `git status` of the worktree first.
- An Opus check before the build split two tickets and found wrong criteria in both; ask for it before dispatch, it took 3 minutes.
- `pkill -f <name>` over ssh kills its own shell when the name is on the same command line.
- A script that presses keys names the item it presses (`vm_walk.py`) and puts everything back (`vm_console_state.py`).
- Every Opus review found something real (a check that stayed green when nothing started). Do not skip them.
- Agents wait only with `scripts/wait-for.sh`; still 63 expired caches (14 M tokens) in lead-114: waits of 175 s often took 350 s on the busy PC, and 38 gaps lay between two calls. Ask for 120 s when builds run. A fresh agent for a small round 2 is cheaper than resuming one over about 200k tokens.
- A test that must do things *before* a late answer holds the answer (`mockDelayPidAnswers(-1)`). A wrapper passes the real exit code on.
- At most five builders: at 100 % CPU `dev.ps1 docs` took 14 minutes instead of 3.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-23 to 26 (lead-113, 114) | 523124e7..train 28 | trains 14 to 28, images up to 0.0.135 | lost D-Bus calls at a service's start (2309), a kill that hung a frozen run (2300, 2311), stops of 30 s (now 1.9 s), a sound card lost at a session change (2325) | Windows green on e002c533; Linux run still to do | 0.0.135: 31 of 39, the rest judged above |
| 2026-12-26 (lead-115) | train 28..local main | 2290, 2321, 1626 closed | card numbers that could differ from the move (2290); an import message that could be false; the adapter crash (2333) | Windows and both Linux jobs green on cc2a73eb; Windows green on the merged main | none (no image) |

Paper Plane cursor: read `changes` from 23214 (lead-115 is in it).
