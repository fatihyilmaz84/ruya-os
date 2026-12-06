# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-70 (Sonnet, 2026-12-06 09:00 - 16:00; owner present at the start, then away; handed off on the owner's "this takes too long")

- **Review range:** ffd81b3c..HEAD (HEAD is the lead-70 docs commit). **Paper Plane `changes` cursor:** 14088 at the start; call `changes since=14088` once and take the new cursor. Nothing in flight except the image chain below; no worktrees of the lead's (two `.claude/worktrees/design-*` belong to design sessions: leave them).
- **Merged (all gates GREEN, 2648 QML, 0 failed; Opus reviews, API reviewer on 1512 and 1315):** RUY-1530 (one A11.7 member-order rule `ruya_ids::check_member_order`; mock, index and mover call it; vm-roms-check seed fixtures follow), RUY-1512 (global Flatpak deny = the classifier's projection, 16 entries, `FLATPAK_TOKENS`, baseline `flatpak_tokens`, `vm-platform-check.sh sandbox` extended), RUY-1315 (samples/chip8: SDL3 front end, door client, held retry 3 x 600 ms, CC0 hex ROM, `chip8` in systems.toml, `.ch8`-under-image lint; round 2 fixed an FX1E/restore bug).
- **The RUY-1512 gate was RED once** (`ruya_ids::check_member_order` not found in the mock build; the function existed), then GREEN after `cargo build -p ruya-ids` and touching `ruya-ids/src/lib.rs`. Cause NOT established (a stale fingerprint in main's `services/target` is the guess). If it recurs, file it as a build-system defect.
- **Image 0.0.115 chain is RUNNING** (started 12:57 from 2befe2f8: `wsl ... scripts/image-chain.sh 0.0.115 oci`; build PASS 173 min, drivers PASS, make-disk then oci in progress at 15:53). Watch `output/chain/summary.txt` until `CHAIN OK` or `CHAIN FAILED` with a Monitor of at most 29 min, re-armed (keep the chat alive). Do not run `dev.ps1 test` beside make-disk (WSL memory, lead-8). The chain started before the lead-70 docs commit; the image holds the code of 2befe2f8 (docs/CLAUDE.md changes since are not in it).
- **Uncommitted before this commit:** root `CLAUDE.md` gained the keep-the-chat-alive rule (owner, 2026-12-06). It is now about 10.9 KB (budget 10): prune one other rule when you next touch it. Because it is outside `docs/*.md`, `push-main.ps1` runs the full `test`: push AFTER the chain ends.

## Do first
1. When the chain says `CHAIN OK`: `.\scripts\free-space.ps1`, then `.\scripts\push-main.ps1` (full test; `-DryRun` says), then the VM queue `.\scripts\vm-queue.ps1` (RUY-390 comments of lead-68, 69, 70). Needs: `rom-reader` and `chip8` binaries built by hand in WSL (`make -C samples/rom-reader rom-reader`, copy next to the script; RUY-1531), `scripts/lib/vm-flatpak-rt.sh` ships with the queue. Must-pass: `vm-platform-check.sh sandbox` (measures the token table: `/` refused, `~` stored as `home`, Flatpak 1.18.4; if `~` is NOT stored as home the Store must keep emitting the per-app `!~`: fix before anything ships), `roms`, `rom-reader`, `vm-roms-check.sh seed` and `seed big` (index now carries `primary`; big = m000.cue + 127), session check/display/-Shutdown (time the Qt runtime export), x11, rom-fd spike, art cache dir. Record each result on its ticket (`Verified: vm`, numbers), update RUY-390.
2. Dell (0.0.114 now): `scripts/dell-update.sh 0.0.115` (the oci is on F:), then steam-pause and Half-Life under the global (RUY-1486), report `Dell: <what>`.
3. Drop this stale line if still present: the real gamedata index now enforces A11.7 (RUY-1530).

## Plan next (5a)
- Ready for a builder after review: RUY-1534 (vm-platform-check `chip8` mode), RUY-1531 (vm-queue builds rom-reader + chip8 in WSL; edits vm-queue.ps1), RUY-1538 (floor follow-ups), RUY-1535 (save.c copy lint), RUY-1532/1533 (small). They are `inbox` Backlog: review and move to Ready.
- RUY-1367 needs a Claude Design canvas first; then RUY-1492. RUY-1536 (SaveDone exempt from the rate buckets while a Stopping is pending) is lead-owned: Opus review first. RUY-1537 goes to `ruya-architect` (does the Store floor read a third-party runtime's metadata?). RUY-1455: replace the held retry in chip8 and rom-reader with HeldChanged when built.
- Also still open from lead-69: RUY-1527 (art cache VM check), 1528 (runtime builders onto the lib), 1529 (rom-reader teardown + doc notes).
- Architect audit last ran focused in lead-69; a general one is due in about 2 sessions.

## Concerns (ranked)
1. Nothing merged since lead-66 is VM-verified until the queue above passes; the token table of RUY-1512 is the biggest unproven assumption (read from Flatpak's source, not measured).
2. Floor: host-root stays granted to apps on any image older than 0.0.115 (rollback re-grants; accepted, not in production).
3. A 173 min image build blocks a lead session: start it as the LAST step of a batch, from a session that expects to wait, with Monitors of at most 29 min.
4. RUY-1477 (logind `closing` sessions) open; Steam goal paused (owner).

## Process in lead-70
- Pre-build review again changed both tickets (1315: no such "semantic actions" interface, SDL gamepad instead; no helper for a lone .ch8; hex-text ROM because lint-text refuses binaries; two ruya-systems tests to rewrite). Keep them.
- A builder whose final report is refused (one report per result) has still written its Outcome and handoff to the ticket: read the ticket (`get`), then send to review.
- Owner rule added: keep the chat alive (root CLAUDE.md). Process: that, nothing else.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-06 (lead-70) | ffd81b3c..HEAD | 3 merged (1530 r1, 1512 r1, 1315 r2) | 2 pre-build reviews rewrote 2 tickets; 1 blocking (1315 FX1E restore) + 6 small fixed; 7 filed (1532-1538); 1 gate RED then GREEN, cause unproven | 3 gates GREEN (2648 QML, 0 failed) | 0.0.115 built (173 min), queue pending |
| 2026-12-05 (lead-69) | 17cd361e..HEAD | 3 merged (1480 r3, 1515 r2, 1308 r1) | 3 pre-build reviews rewrote 3 tickets; 2 blocking; architect A11.7 + A15 (i) count; 5 filed (1527-1531) | 3 gates GREEN (2 full: 2648 QML) | none; ci-samples-linux green (WSL) |
| 2026-12-05 (lead-68) | b3fa54da..17cd361e | 3 merged (1504, 1495, 1307 r2) | 4 pre-build reviews rewrote 4 tickets; 1 blocking; architect A15 (i); 13 filed | 3 gates GREEN | none; 0.0.115 stopped (owner) |
