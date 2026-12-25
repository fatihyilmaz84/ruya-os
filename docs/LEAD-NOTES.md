# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, keep-alive, `lead-clock.ps1 -Seen` when the owner writes, `stale-procs.ps1 -Stop` at the start and the handoff). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), image **0.0.134**; the unit `lead-keep-awake-4` holds it awake until about 02:40 on 2026-12-26.

**Owner's rules in force:** ROM work first whenever something can be built, then the redesign (Hub tabs, game library, game page, Home, overlay, Store), saves; controllers in the order of RUY-449's outcome. Small follow-ups are fixed in the branch, not filed. Opus for complex builds and reviews. **The owner uses the Dell again:** tell them before an update, a restart, sound or keys; test as `p5` ("Testuser", no PIN), leave `p1` alone. No script that presses keys runs there from before RUY-2308; the first run after it is watched. RUY-2217 (Gears) is parked.

## State after lead-114 (Opus 5.6, 2026-12-25)

- **Pushed:** up to train 27 (afef1622): 2289, 2033, 2240, 2292, 449, 2290 (service half), 2300, 2301, 2309, 2034, 2307, 2308, 2311, 2296, 1626. Gate and Linux shell run green on that commit; GitHub CI: `gh run list -L 3`. The tickets stay In Review until their VM evidence on 0.0.135.
- **Lanes** (worktrees in `D:\dev\RuyaOS-worktrees`; the ticket's last comment has the exact state):

| Ticket | Worktree, branch | What it needs |
|---|---|---|
| **RUY-1626 sound (urgent, 4th time)** | merged after four rounds | The wanted output is a state with bounded tries (a random walk is in the tests). Not proven on the Dell: with 0.0.135 restart the compositor ten times with Speakers saved, then with HDMI and with headphones, and compare ListOutputs, the Hub's Audio tab and the running card. RUY-2320 is the follow-up |
| RUY-2312 + 2315 Store catalog | ADR-A25, t/RUY-2312-store-catalog | round 3 (six points) started 2026-12-25 22:40; then a delta review |
| RUY-2296 Storage games | merged | VM: `drive-door` with 0.0.135 |
| RUY-2035 Notifications tab | RUY-2200, t/RUY-2035-hub-notifications | code (Opus), design and UX review started 2026-12-25 22:40; two lead decisions on the ticket |

- **Read `output/LEAD-NOTES-114-local.md` first** (not in git, this repository is public): branches that are never merged or pushed, and what stays inside the project.

## Next, in order
1. The lanes above into train 27 or 28; before a gate: `cargo test --workspace --no-fail-fast --locked`, `lint-test-parts.ps1`, `dev.ps1 docs`; after a merge conflict in QML also qmllint on the file and `dev.ps1 qml <its test>`.
2. **Image 0.0.135** (worktree `image-0.0.129`; `play-vm-files.sh`, `image-chain.sh 0.0.135 oci`), VM list: `drive-check`, `drive-door`, `manage`, `drive-move`, `policy` (roms); session `frozen-kill`, `check`, `services-lost`, `display` + `display-clean`; `vm-x11-check.sh`; `vm-input-check.sh match` and `close`; `vm-app-check.sh flow`; `vm-saves-check.sh check`; `vm-audio-check.sh`; `vm-store-check.sh offline`, `vm-romfetch-check.sh offline`; `vm-play-check.sh launch-windows`. Evidence for: 2237, 2272, 2289, 2292, 2033, 2034, 2300, 2301, 2307, 2308, 2309, 2311, 2312.
3. Then the Dell: the sound test above; freeze OutRun as p5 and Kill (2300, 2311); `dell-glass-check.sh`, `dell-hub-check.sh`.
4. **ROM:** 2290 shell half (cards; put the words about moving back) after 2307 and 2296; 2297, 2298, 56, 57; 2310; 2318.
5. **Controllers:** 2313 first (urgent), 2302 + 2303 together, 2304, 2305, 2314 (list of tested games), 418, 419, 2299 (`ruya-input`); 2306 needs the architect.
6. **Hub** 2036, 2037, 2038, 2278, 2287, 2288, 2291, 2295; game page 2157, 2156 (with 2102); Home 2068, 2103, 2077, 2091, 2131, 2132, 2126; overlay 2043 to 2045 with 1055; Store 2178, 2184, 2316.
7. **Saves:** 2245 with 2214 (drops the "not built" exception in three places), 2209 to 2212, 147. Also 2264, 2317, 2221, 2193. `dev.ps1 shots` on main is due. Small findings: RUY-2319.
8. **With the owner on the Dell:** the evening with real pads (449, 1184), a controller after waking in a Steam game (786), a profile change with a paused Steam game (2264), the hold on Home.

## Questions for the owner (asked; do not repeat as a closing question)
Maker as "Made by" / "Yapımcı" in Information (blocks 2156); controller support in Information only; 2194 hint shade; 1867 archive formats; 2167 LT/RT paging; 1942 shipping ports; 1953 art source; 2142 same id from another maker (advice: refuse); 2215; 1863 ROM Manager art (rejected twice, do not ship); search words of last week on a shared TV; Xbox as default for unknown Windows games.

## Lessons
- **Look before naming a cause.** I told the owner their silence was my script's doing; the screen showed another output than the one in use, and that was the bug.
- A script that presses keys names the item it presses (`vm_walk.py`) and puts everything back (`vm_console_state.py`).
- Every Opus review of the day found something real ("ok" for a kill that failed, a move without room, an answer for the wrong drive). Do not skip them.
- Agents wait only with `scripts/wait-for.sh` (their cache lasts 5 minutes); a fresh agent for a small round 2 is cheaper than resuming one over about 200k tokens.
- A test that must do things *before* a late answer holds the answer (`mockDelayPidAnswers(-1)`), it does not race a timer. A wrapper passes the real exit code on: I called a red Linux run green once.
- At most five builders: at 100 % CPU `dev.ps1 docs` took 14 minutes instead of 3.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-23 to 25 (lead-113, 114) | 523124e7..train 27 | trains 14 to 27, images up to 0.0.134 | lost D-Bus calls at a service's start (2309), a kill that hung a frozen run (2300, 2311), stops of 30 s (now 1.9 s), the list above | green on afef1622, Windows and Linux | 0.0.134: 38 of 46, the rest judged alone; open: NOSUCH.dll (2308), firstparty icon (1863) |

Paper Plane cursor: 23098.
