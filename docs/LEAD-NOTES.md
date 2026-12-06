# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-71 (Sonnet, 2026-12-06 15:20 - 21:30; owner present throughout; handed off at 60 % context)

- **Review range:** 8f65c71c..HEAD (HEAD is the lead-71 docs commit). **Paper Plane `changes` cursor:** 14209 at the start of the handoff; call `changes since=14209` once and take the new cursor. Nothing in flight, no builder worktrees of the lead's (two `.claude/worktrees/design-*` belong to design sessions: leave them; an empty folder `D:\dev\RuyaOS-worktrees\RUY-1531` could not be deleted, a handle held it: remove it with `worktree-done.ps1 -Leftovers -Remove`).
- **Merged and pushed (gate GREEN: the builder's run covered main; Linux CI job PASSED; GitHub Actions not checked):** RUY-1531 (`scripts/sample-vm-files.sh` builds rom-reader and chip8 into `output/sample-vm/`, the queue ships them; built once by hand in WSL, both exist), RUY-1532 (`entry_rules.rs`: one home for the ROM entry-shape rules), RUY-1533 (the mock names the offending member), RUY-1534 (`vm-platform-check.sh chip8`, `vm-roms-check.sh seed chip8`, the queue ships `test.ch8.hex`; `sample_build`/`sample_clean` shared), RUY-1535 (lint: chip8's save.c/h are copies of hello-game's). Rounds: 1535 r2, 1534 r2, rest r1.
- **VM queue on image 0.0.115 (from 2befe2f8): 18 of 24 PASS** (`output/vm-queue/`). Failures and their tickets: RUY-1549 (check bugs: Fedora python layout in `vm-flatpak-rt.sh`, the host-python path in the platform check, the sandbox work dir, the /var/run case), RUY-1550 (Flatpak is 1.18.6 and REFUSES bare `xdg-run`: baseline row, global deny of 15 entries and `negations()` follow; **the shipped global override is valid and denies what is claimed, measured**), RUY-1551 (product bug: a frozen app whose scope dies from outside never ends; needs the architect). Not run yet: rom-reader, chip8, seed big, rom-fd spike, art cache dir, update/rollback drill. The Dell is still on 0.0.114.
- **Dell finding (owner report):** Monster Boy is hung since Hub > Suspend at 13:26 (input reaches its pad; the game does not draw; sound plays). **RUY-1548 (urgent, hard):** the Hub's close thaws the game and the machine sleeps mid-frame (`Shell.qml:3171`); the rule is "an app is never running when the machine sleeps"; ask `ruya-architect` about the NVIDIA no-freeze drop-in (`SYSTEMD_SLEEP_FREEZE_USER_SESSIONS=false`) on non-NVIDIA machines. The hung game is still on the Dell (evidence captured; the owner may Quit it).
- **Owner decision taken:** RUY-1542, player 1's own pad is re-seated silently after the 60 s hold (ADR-017 point 9 amended in `00-overview.md`, committed with this handoff); built by RUY-1547 (complex: Opus reviews). It is a real gap but did not cause the Dell hang.
- **Disk:** D: filled to 3 GB after the qcow2 build (free-space.ps1 ran; its WSL `--compact` took over 70 min and blocks every WSL command meanwhile); the owner freed more. Remove merged worktrees at once.

## Do first
1. `changes since=14209`; `git status` clean. D: free space.
2. Plan: RUY-1548 first (Opus pre-build review, `ruya-architect` for the freeze/sleep model and the NVIDIA drop-in; Opus builder and reviewer), then RUY-1549 (normal), RUY-1550 (complex, security: Opus reviews), RUY-1551 (architect first), RUY-1547. Small: RUY-1538, 1539, 1540, 1541, 1543, 1544, 1546 (may duplicate RUY-1187), 1545 closes with 1548. `inbox` lines are filed as Backlog; review and move to Ready.
3. After RUY-1549 and 1550 merge: ONE image build (`image-chain.sh`, 173 min: start it as the last step of a batch from a session that expects to wait), then the whole VM queue (add `vm-platform-check.sh rom-reader`, `chip8`, `sandbox`, `vm-roms-check.sh seed big`), then `scripts/dell-update.sh`, steam-pause and Half-Life (RUY-1486), report `Dell: <what>`. The 0.0.115 image lacks the check fixes of main (the checks run from the repo, the image only needs the services of 2befe2f8, so the queue can be re-run on it for RUY-1549's modes before the next image: do that first).
4. Root `CLAUDE.md` is about 10.9 KB (budget 10): prune one rule when you next touch it.

## Concerns (ranked)
1. Games hang across Hub Suspend (RUY-1548): every Dell test of a game after a suspend is suspect until fixed.
2. Nothing since lead-66 is VM-verified beyond the 18 checks that passed; rom-reader/chip8/sandbox modes untested on an image.
3. The RUY-1512 gate went RED once in lead-70 (stale build fingerprint guess): if it recurs, file a build-system defect.
4. A full `dev.ps1 test` takes 50-60 min with four lanes (VM-check lint 982 s, platform-sandbox host section 653 s): consider trimming (process item below). The gate often reuses the builder's green run.
5. RUY-1477 (logind `closing` sessions) open; Steam goal paused (owner).

## Process in lead-71
- Pre-build reviews again earned their place (1531: sibling script, not a bolt-on; 1532: the mover/index differences; the plain_text gap in the index was found by the builder and approved).
- A diagnostic agent told "capture the live state first" found the real cause in one go (a hung game); an earlier analysis from journals alone was wrong about the cause. **Rule for next time: when the owner reports a live fault on the Dell, capture the live state before theorising.**
- The VM queue failures were diagnosed by one Opus agent with the VM (about 12 min, read-only for the repo): the right shape. `free-space.ps1` compact blocks WSL for over an hour: run it only when no WSL work waits.
- Trim candidate (not done): `test-vm-checks.sh` platform-sandbox (653 s) and roms sections dominate the host test; file as a ticket if the next gate is slow.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-06 (lead-71) | 8f65c71c..HEAD | 5 merged (1531, 1532, 1533, 1534 r2, 1535 r2) | 4 pre-build reviews; 2 blocking (1534 duplicate build, 1535 header boundary); 12 filed (1539-1551) | gate GREEN (builder's run reused), Linux CI PASSED | 0.0.115 queue: 18/24, 3 causes found |
| 2026-12-06 (lead-70) | ffd81b3c..HEAD | 3 merged (1530 r1, 1512 r1, 1315 r2) | 2 pre-build reviews rewrote 2 tickets; 1 blocking + 6 small fixed; 7 filed | 3 gates GREEN (2648 QML) | 0.0.115 built (173 min) |
| 2026-12-05 (lead-69) | 17cd361e..HEAD | 3 merged (1480 r3, 1515 r2, 1308 r1) | 3 pre-build reviews rewrote 3 tickets; 2 blocking; architect A11.7 + A15 (i) count; 5 filed | 3 gates GREEN | none |
