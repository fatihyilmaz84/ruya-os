# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up merged worktrees with `scripts\worktree-done.ps1` or reuse them with `scripts\worktree-reuse.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-76 (Sonnet, 2026-12-08; owner: "focus on ROM", then asked for audio and CI help; no builder running; main pushed at 4cb76e17 plus the RUY-1410 merge, push it first)

- **Review range:** 61199ad8..HEAD. **Paper Plane `changes` cursor:** read `changes` from RUY-1586 on.
- **Merged (all gates GREEN, 2734 QML):** RUY-1586 audit (docs/test-audit.md, dev.ps1 stage times), 1583, 1595, 1409 RM-1, 1609, 1596, 1613 (qmltypes guard, one CMake function + lint), 1601 (CI lint repaired: **GitHub CI run 48143831322 green**, first after 9 red of 12), 1410 RM-2a (game page; kit GlideColumn, TextSheet).
- **Image 0.0.116 (main of 12-08 morning):** CHAIN OK, smoke, vm-roms-check import/seed, vm-library-check roms, vm-store-check check/downloads, conformance 30/30 PASS. **Dell updated to 0.0.116.** Open: `vm-session-check.sh sleep` pass 2 fails (RUY-1619); Dell Hub > Suspend > wake needs a script (RUY-1620). Build chain took 164+83+32 min after a WSL hang under 3-lane load (cost ~4 h): keep lanes light while an image builds.
- **Dispatch next:**
  1. **RUY-1614 RM-2b** (Fix match sheet; reuse the RUY-1609 worktree: `scripts\worktree-reuse.ps1 -Worktree D:\dev\RuyaOS-worktrees\RUY-1609 -Branch t/RUY-1614-...`, record its stage table on RUY-1604 = spike criterion 2; needs a "Lead review before the build" comment, Opus pre-build if it touches the contract).
  2. **RUY-1619** (VM sleep check pass 2, high), **RUY-1620** (dell-sleep-check.sh, high), **RUY-1416 PW-4**, **RUY-1421** (boundary checks).
  3. Plan: RUY-1430 (VM lint python-start fakes, speed), 1598, 1603 (path-aware gate, complex), 1605 (batched merges), 1617 (worktree-new.ps1 with Git for Windows), 1621 (Badge name-language caps, with RUY-804), 1624-1626 (audio, see below), 1628 (shots flake `activeProfile`), then RUY-1390 / Kit-3 RUY-1406 / delivery 1368 (Opus pre-build each).
- **Dell sound:** silent after the update, back after the output was re-selected to Speakers and unmuted (the owner had muted/re-selected at 19:36). Root cause unproven; no software or config difference 0.0.114 to 0.0.116 except kernel 7.3.6 to 7.3.8. If it recurs after a reboot, test `bootc rollback`. RUY-1624 (USB controller outranks HDMI?) is code-read only: its first step is a reproducing test.
- **Paper Plane GitHub issues (EnigmaNL/PaperPlane):** #17, #18, #19 are fixed upstream (v0.35-0.37); #14 fixed in 0.37.0 but **our server is older** (summary still shows one Ready count); #15 open; #16 unreproduced. Asked the owner whether to close #17-19: no answer yet. Upgrading our server to 0.38.0 is the owner's call.
- **Owner decisions open:** upgrade the Paper Plane server; WSL vhdx off the USB drive (RUY-957) / profile image build stages (no answer); kill the 3 old `python3.exe -` stubs (3, 6, 7 Dec) and run `worktree-done.ps1 -Leftovers -Remove` for RUY-1531 / RUY-1581 folders (the classifier denies the lead).

## Concerns (ranked)
1. Sleep rule not Dell-verified (RUY-1619, 1620); no listening check exists on the Dell.
2. The ROM Manager has no path to the console (Kit-3, door 1390, delivery 1368, shell Delete card RUY-1367); all host-verified against the kit mock.
3. Gates flake under load (shots `activeProfile` RUY-1628, lost activation RUY-682, tst_whos_playing RUY-1576).
4. Root `CLAUDE.md` is about 10.9 KB (budget 10), this file about 6 KB: prune when next touched.

## Process in lead-76
- A fresh worktree is cold (full `test` 3139 s); a reused one was 1564 s (RUY-1604, adopted in LEAD.md 4b). Create worktrees with `"$env:ProgramFiles\Git\cmd\git.exe" worktree add`; the PATH git writes unreadable gitdir links (RUY-1617).
- A ticket must be Ready before a builder can claim it (the lead can `claim` with `override`). Never `update description` without resending the whole text (it replaces it; RUY-1604 was rewritten).
- Incremental kit build left a stale qmltypes (RUY-1613, fixed): first warm gate after it was green.
- `worktree-done.ps1` removes a merged worktree at once: do not run it "to look at usage".
- Orphan fixture servers hold port 18197 (fixed in RUY-1601: free port + trap).

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-08 (lead-76) | 61199ad8..HEAD | 9 merged (1586, 1583 r2, 1595 r2, 1409 r2, 1609 r2, 1596 r2, 1613 r1, 1601 r1, 1410 r2) | 12 blocking found by review, all fixed; about 30 filed (1596-1629) | GREEN 2734 on every gate | 0.0.116: boot, roms, library, store, conformance PASS; session sleep pass 2 FAIL (1619); Dell wake not run |
| 2026-12-07/08 (lead-75) | 5d39aff5..61199ad8 | 6 merged | 3 blocking, all fixed; about 20 filed | GREEN 2718 | none |
