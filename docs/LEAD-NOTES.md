# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a turn, Monitors of at most 29 min). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The context window is 400k; a fresh lead starts at about 25 %.

## State after lead-91 (Sonnet 5.5, 2026-12-15; focus: the ROM Manager)

- **Review range:** `e65e01ad..HEAD`. Merged and Done in lead-91: **RUY-1492** (import client + ImportSession), **RUY-1738** (the access card), **RUY-1416** (RomsManage.Play end to end), **RUY-1767** (`identified b` in the Entry record and ListRoms), **RUY-1766** (the access picker). Every one had an Opus code review (rounds: 1492 two, 1416 two, 1766 two, 1738 and 1767 one), UI tickets also design, UX and API reviews: 0 open blockers. The full test on `main` after the last merge: **ALL GREEN, 3059 QML passed**. Pushed at the end of the session (`git log origin/main -1`; check `gh run list -L 3` for the GitHub clippy/qmllint run).
- **Nothing is in flight:** no worktrees, no builders, no open review. `git worktree list` shows only the main checkout. The image-0.0.119 worktree and a stale folder were removed. QEMU is not running; `output\qcow2\disk.qcow2` is the 0.0.119 disk.
- **Nothing is on an image yet** since 0.0.119: build one image of `main` (one per batch, after merges: `LEAD.md` step 2) and run the VM queue (RUY-1638 lists the pending checks: `vm-platform-check.sh roms` and `manage`, the shell's import client with a hot-plugged exFAT stick, the owner watcher, conformance `the-manager-fixes-a-match`). RUY-1662 (`vm-rom-manager-check.sh`) and RUY-1762 (the queue hot-plugs a stick, else scan/import silently SKIP) are the tickets that make this end to end.
- **Filed in lead-91 (all Backlog `inbox`, plan them):** RUY-1769 (AppGate: validProfileId), **RUY-1770** (the access queue head: an unshowable or background-app request must not block newer ones; the picker landed, so it can be built now), RUY-1771 (access card polish), **RUY-1772** (LEAD DECISION: does the limit-reached toast bypass "Don't interrupt games"), RUY-1773 (the instance ROM cap needs its own AnswerAccess status: the toast lies today), RUY-1774 (picker polish: cap and Share hints, long-list cue, readable error, short-list height, Guide vs card rule, Y action, the three 04 SPEC GAPs: textDim only on glassOpaque sheets, the several-mode peek, content-height sheets; conformance abuse cases), RUY-1775 (manager Play follow-ups: refusal in setup, PreparePads, the picker over Home, kit gallery text, the 0xC0000005 crash under load), RUY-1776 (roms.md "ignore unknown keys"; run the new conformance case; the VM-check lint's cost under load). RUY-1764 got the "Play pending cue" gap. RUY-1679 (ROM Manager: enable Play + OpenArt art) is partly done by RUY-1416: re-read it before dispatching.
- **Ready now:** RUY-1740 (the import sheet; needs a design session for the copy boards first: both its blockers 1492 and 1738 are merged), RUY-1741, RUY-1662, RUY-1762, RUY-1764 (busy cue: one rule for the confirm card, Play and the access card), RUY-1763, RUY-1733, RUY-30; RUY-1765 (PW-4b DefaultApp) needs an architect amendment of A13.5 first. Architect audit due around lead-93.
- **Stale canvas:** "RuyaOS ROM Door": the `m-*` error-toast boards and toast copy rows (the toast was dropped); `docs/design/rom-door/` is unchanged. The 04 texts for the three SPEC GAPs above are not applied yet (RUY-1774 item 12).
- **Docs still to apply:** `rom-manager-door.md`: the wait for the front counts against the 600 s and the card stays up while the delete runs.
- **Owner questions open:** the Paper Plane server 0.38.0 upgrade; the Turkish toast copy read (RUY-1716); RUY-1772 is a lead call.

## Concerns (ranked)
1. A crash or a PC sleep loses or stalls agents and gates: builders commit WIP; **the session asked the app to keep the PC awake (`request_keep_awake`, session_idle)**; do the same at the start of a lead session.
2. Full tests crash rarely (0xC0000005 in Qt Multimedia/FFmpeg start: tst_quickmenu, tst_input_route_windows, tst_input_navigator) and `tst_sounds` flakes at double load; a first full test of a lane took 5264 s with four lanes running (3806 s of it the VM-check lint). Run at most three lanes plus a gate.
3. Windows Git Bash hides Linux-only failures of `scripts/test-vm-checks.sh` (RUY-1759); RUY-1762 changes the queue.
4. The shell's QtDBus side (import client, owner watcher, access card, picker, play) is unverified until a live shell runs on an image.

## Process in lead-91
- Two lead sessions overlapped for an hour (the old lead saw my builders' commits and wrote "builders survived the crash"). When starting while another lead session is idle, `SendMessage` it first and say who owns which worktrees.
- `worktree-reuse.ps1` keeps the old folder name for the new branch: say so in the builder brief. All worktrees are removed now.
- One merge gate per batch worked: merge the approved branches one after another (resolve 03/04 conflicts by hand: keep both sides; a three-way check of which side changed each line is quick), run `merge-gate.ps1` once, push once.
- A review wave on a UI ticket (code, design, UX, API) takes 10-50 min; only the Opus code reviewer found real blockers (1416: a second play re-points the open picker; 1766: the profile gate had no test); the API reviewer found one real gap on 1416 (a manager app not in front could start a game: now answered `failed`). Keep the API reviewer for consent and door tickets; skip UX unless a new flow.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-14 (lead-89) | 17b82187..HEAD | 9 merged (1724, 1742, 1722, 1723, 1737, 1744, 1686, 1720, 1755) | 5 CHANGES_REQUESTED rounds (6 blocking, all fixed), 1 API review, ADR-048 A16 accepted, 14 tickets filed | GREEN (2912 passed; Linux CI job PASSED) | `manage` 72 PASS on 0.0.118 |
| 2026-12-15 (lead-90, ended by a crash) | 9ad34759..fede9056 | 2 merged (1734, 1736) | 4 Opus pre-build reviews, 11 tickets filed | gate 1736 lost; push-main GREEN | image 0.0.119: imageinst 37, manage 74, roms-check 176, scan 38, import 51 PASS |
| 2026-12-15 (lead-91) | e65e01ad..HEAD | 5 merged (1492, 1738, 1416, 1767, 1766) | 3 CHANGES_REQUESTED rounds (5 blocking, all fixed), 12 reviews, 9 tickets filed (1769-1776) | GREEN (3059 passed; Linux CI job PASSED at the first two pushes) | none (an image of this batch is next) |
