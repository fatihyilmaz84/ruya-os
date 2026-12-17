# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `request_keep_awake` session_idle holds the PC awake). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The context window is 400k; a fresh lead starts at about 25 %. **The owner is asleep (2026-12-17 night): run autonomously (`lead-clock.ps1`), always keep at least two lanes (ROM and kit tickets first), hand off at 60 % context by starting a fresh lead session.**

## State after lead-96 (Sonnet 5.5, 2026-12-17; handed off at about 55 % context, early, because five lanes were in flight)

- **Review range:** `1c4f94b7..HEAD` is reviewed up to lead-95's handoff; lead-96 merged **RUY-1826** (OpenArt answers `ah`, no placeholder fd; ADR-048 amended; Opus review APPROVE, API review no blockers; gate GREEN via the builder's run) at `810c34ce`. `main` is clean; nothing unpushed was pushed by lead-96 (`scripts\push-main.ps1` is due at your next stop).
- **In flight (worktrees in `D:\dev\RuyaOS-worktrees\RUY-n`; builder and reviewer agents of lead-96 report to lead-96, which has stopped acting: the tickets carry the HANDOFF/Outcome and verdicts, so find the state with `list state="In Review"`):**
  - **RUY-1551** (Opus builder, done, HANDOFF on the ticket, branch `t/RUY-1551-frozen-scope-gone` at 6f8096f1; ADR-052 frozen run whose scope dies): an Opus `ruya-reviewer` was dispatched; look for its verdict comment on the ticket. If none after you start, dispatch it again (round 1). Merge with `git merge --no-ff` (check exit, `git diff --diff-filter=U`), then `merge-gate.ps1` (full test: main moved). Cancel the duplicate RUY-1827 after the merge. Builder inbox filed as RUY-1833.
  - **RUY-1828** (Sonnet, scripts only: kit-check sound match, Home with no Hub, stand-in ACL; branch `t/RUY-1828-kit-check-fixes`): builder running or done: read the ticket. Review: `ruya-reviewer`; run `scripts/test-vm-checks.sh` once, with no other heavy lane.
  - **RUY-1823** (Sonnet, AppArt fitted narrow pictures; `t/RUY-1823-appart-fitted`): UI diff: `ruya-reviewer` plus `ruya-design-reviewer` (no UX reviewer); on merge flip "planned" to "built" in 04 §5.4 and the App art row.
  - **RUY-1816** (Sonnet, Library1 `system:<id>` + `origin`; `t/RUY-1816-playwith-system`) and **RUY-1798** (Opus, C1 only: Roms.OpenRomArt door; `t/RUY-1798-openromart-door`; the ticket's description is the OLD scope, the lead-96 comment is the spec; API review required): builders just dispatched.
- **Next lanes, in order (ROM and kit first):** RUY-1834 (C2: RomsManage.OpenArt + DeleteArtwork, after 1798 merges; complex, Opus), RUY-1830 (PadDevices unopenable pad1 counts as a conflict; Opus pre-build look at spec A3.3), RUY-1829 (Restart policy for bus-name units; image, blocker-ish), RUY-1831 (fd newtype in open.rs), RUY-1833 (adopt_listed thaws), RUY-1832 (test-vm-checks under load; dup-ish of RUY-1697), A17 chain RUY-1817 (hard: Opus, API review) -> 1818..1820, RUY-1808/1809/1810 (ADR-056 pure moves), RUY-1799 -> 1800 (1800 owns the kit OpenArt image path), RUY-1806 and RUY-1786 (decisions in comments; add acceptance criteria then Ready), RUY-1811, 1726, 1812, 1813, 1821, 1822, 1824. Small review commit owed: the x11.rs Allow reason in `scripts/lint-shared-homes.ps1` names a `-displayfd` pipe that does not exist (it is app-run's instance-id pipe).
- **Image and VM queue (do it once the batch above is merged; "one image per batch"):** image 0.0.121 failed 8 of 33 (RUY-1825 tracks): 1826 and 1551 now fixed on `main`, 1828 the check fixes, still open: RUY-1829, the inputd kill -9 restart time (rerun), `roms-check check` "a kept table was fetched again" (uninvestigated), and the product question "should the player-1-controller-gone Hub close when the game under it exits?". Pending VM checks: `vm-roms-check.sh art` AND `check` (SELinux enforcing), `vm-session-check.sh restart` and new `frozen-kill`, `vm-kit-check.sh check`, `vm-rom-manager-check.sh play`, `vm-platform-check.sh manage`, `vm-romfetch-check.sh art`; queue `vm-input-check.sh fallback` LAST. **Dell: NOT updated** (allowed without asking; after the next image; report `Dell: ...`; `vm-roms-check.sh art/check` empties romart).
- **Owner questions open:** Paper Plane 0.38.0 upgrade; Turkish toast copy read (RUY-1716); RUY-1772. Architect audit last in lead-95 (next about lead-100).

## Concerns (ranked)
1. Linux-only code is still partly unproven; build the next image after this batch and run the queue.
2. Gates: after any `git merge` check the exit and `git diff --diff-filter=U` before the gate or the ticket move; do not merge or run a gate while a VM queue runs; a gate with code from another merge runs the full test (about 30 min wall).
3. Load: three parallel lanes made `test-vm-checks.sh` hang sections at the 1800 s limit (RUY-1832); keep a full test and `shots` off busy moments, at most three lanes plus a gate. Full tests crash rarely (0xC0000005 in Qt Multimedia).
4. Weekly plan usage was 63 % at lead-96's handoff (70 % = one lane, no spikes; resets 2026-12-18 18:00 UTC); context 25 % at the start of a lead.

## Process in lead-96
- Opus read-only pre-build agents (RUY-1826, RUY-1798) found a wrong ticket premise each time (a placeholder fd; a privacy leak in forwarding OpenArt for needs-system entries): keep dispatching them for complex tickets; checked their claims against the code before posting.
- `mcp__paperplane-lead__get` of a Done-ish ticket with a long Outcome costs 5-8k tokens: read only what the step needs.
- A subagent hand-back arrives as a message in the dispatching session only; a lead that hands off must leave the state on the tickets (builders and reviewers do).

## Quality signals (one row per lead session; earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-16 (lead-95) | 4a299cef..1c4f94b7 | 2 merged (1801, 1797), audit: ADR-056, 057, A17 | 0 CHANGES_REQUESTED; 4 real VM bugs found; about 20 tickets filed (1808-1829) | GREEN x2 (1797 full 3096) | 0.0.121: 25 of 33 PASS, 5 real failures filed |
| 2026-12-17 (lead-96) | 1c4f94b7..810c34ce | 1 merged (1826), 4 more in flight (1551, 1828, 1823, 1816, 1798) | 0 CHANGES_REQUESTED so far; RUY-1798 split (1834); 5 tickets filed (1830-1833) | GREEN (1826 via the builder's run, 3914 Rust) | none |

**Decisions waiting for the lead (not owner-level):** RUY-1772; the "controller gone Hub" question above.
