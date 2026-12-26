# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, keep-alive, `lead-clock.ps1 -Seen` when the owner writes, `stale-procs.ps1 -Stop` at the start and the handoff). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image **0.0.135** plus the sound trial of RUY-2325 under /etc; nothing holds it awake now (`systemd-run --unit=lead-keep-awake-6 systemd-inhibit --what=sleep:idle ... sleep 4h`).

**Owner's rules in force:** ROM work first whenever something can be built, then the redesign (Hub tabs, game library, game page, Home, overlay, Store), saves; controllers in the order of RUY-449's outcome. Small follow-ups are fixed in the branch, not filed. Opus for complex builds and reviews. **The owner uses the Dell again:** tell them before an update, a restart, sound or keys; test as `p5` ("Testuser", no PIN), leave `p1` alone. A script that presses keys runs there only when the owner was told and the lead watches (the first run of `dell-glass-check.sh` and `dell-hub-check.sh` with 0.0.135 is still to do). RUY-2217 (Gears) is parked.

## State after lead-114 (Opus 5.6, 2026-12-26, 02:05)

- **Pushed: up to train 27 (afef1622). Train 28 is merged in local main (e002c533) and NOT pushed:** the Windows gate is green on it (01:58, 5841 passed); the Linux shell run was stopped so that the owner could put the PC to sleep. Do first: that run on main (worktree LINUX-CHECK, detached; put it on the commit of main), check that `t/planted-link`, `t/RUY-2219-readonly-grants` are not in main and the branch t/RUY-2312-store-catalog is not pushed, `push-main.ps1`, watch CI. Train 28: 2035 (Notifications tab), 2313 (switches are hardware), 2325 (sound group), 2312 with 2315 (Store catalog), drive-check's fixture.
- **Dell on 0.0.135.** Sound: WirePlumber lost the card at a session change (22 refusals in 17 starts, one start silent). With the fix by hand 40 starts, 0 refusals, Speakers and HDMI 10 of 10. OutRun frozen and killed twice as p5: gone in 0.9 s.
- **VM round 0.0.135:** 31 of 39, the rest judged: firstparty icon (1863), drive-move's NTFS remount step (2324), the others green in round two. `vm-input-check.sh uinput` red as expected (the rule is in the next image).

| Ticket | Where | What it needs |
|---|---|---|
| **RUY-2290** drive cards of the ROM Manager | worktree RUY-1877, t/RUY-2290-drive-cards 6b9defa1 (clean) | round 2. Two blocking findings (the card can show other numbers than what moves; each answered request is read twice), then the small points of the code, API, UX and design reviews: all on the ticket. **Not merged before the first is fixed: the merge opens the door.** Then a delta review, VM `drive-door` and `manage`, one real Move on the Dell |
| RUY-2325 sound | merged | next image: `vm-audio-check.sh`, `vm-session-check.sh check`; on the Dell remove `/etc/udev/rules.d/71-ruya-sound.rules` first, check `getent group ruya-sound` (does sysusers run after a bootc switch?) and `stat -c '%G %n' /dev/snd/*`, then ten starts each on Speakers and HDMI. With nobody signed in the shell takes a new output back: SetOutput and KeepOutput while the compositor is stopped (`output/dell-sound-hdmi.sh`) |
| RUY-2313 | merged | next image: `vm-input-check.sh uinput` and `match` all PASS |
| RUY-2312, 2315 | merged (one commit) | next image: `vm-store-check.sh`; Dell: a boot without network, the Store keeps names and pictures |

- **Read `output/LEAD-NOTES-114-local.md` first** (not in git, this repository is public): branches that are never merged or pushed, and what stays inside the project.

## Next, in order
1. Push train 28 (above); RUY-2290 (table); then **image 0.0.136** and its VM list: `vm-queue.ps1` defaults plus `vm-audio-check.sh`, `vm-session-check.sh check`, `vm-input-check.sh uinput` and `match`, `vm-store-check.sh`, `vm-roms-check.sh drive-door`, `vm-platform-check.sh manage`; `close` only after `display`. Then the Dell checks of the table.
2. **ROM:** 2297, 2298, 56, 57; 2310; 2318; 2324.
3. **Controllers:** 2321 (high), 2302 + 2303 together, 2304, 2305, 2314 (list of tested games), 418, 419, 2299 (`ruya-input`); 2306 needs the architect.
4. **Hub** 2036, 2037, 2038, 2278, 2287, 2288, 2291, 2295, 2323, 2327 (a game without a window says so); game page 2157, 2156 (with 2102), 2326; Home 2068, 2103, 2077, 2091, 2131, 2132, 2126; overlay 2043 to 2045 with 1055; Store 2178, 2184, 2316; sound 2320.
5. **Saves:** 2245 with 2214 (drops the "not built" exception in three places), 2209 to 2212, 147. Also 2264, 2317, 2221, 2193, 2319, 2322. `dev.ps1 shots` on main is due.
6. **Owner's packages:** Zelda 3 starts `start.sh` now, but its old `ruya-rom-exec` calls OpenRom without `max_fds`. A new build, not tried on the console, is `D:\dev\recomp-spike\ruya-port\ruya-rom-exec`; on the Dell p1 got the prepared data, whether it starts is not confirmed. Tomb Raider 1 (GOG) needs DOSBox in its folder (recipe given, not tried). Other old packages with that helper (Sonic 3 spike) may have the same fault. Play Maker (not in this repo): the controller-type field of `play.json` comes first in the RuyaOS format.
7. **With the owner on the Dell:** the evening with real pads (449, 1184), headphones (2325), a controller after waking in a Steam game (786), a profile change with a paused Steam game (2264), the hold on Home.

## Questions for the owner (asked; do not repeat as a closing question)
Maker as "Made by" / "Yapımcı" in Information (blocks 2156); controller support in Information only; 2194 hint shade; 1867 archive formats; 2167 LT/RT paging; 1942 shipping ports; 1953 art source; 2142 same id from another maker (advice: refuse); 2215; 1863 ROM Manager art (rejected twice, do not ship); search words of last week on a shared TV; Xbox as default for unknown Windows games.

## Lessons
- **Look before naming a cause.** The silence was measured only when the check compared what the console says with the stream that really runs in /proc/asound; ten restarts on one output were not enough, HDMI showed it.
- **Read the time of a log before quoting it.** I told the owner a gate was green from the log of the run before.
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

Paper Plane cursor: 23214.
