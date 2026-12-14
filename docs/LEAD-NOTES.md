# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a turn, Monitors of at most 29 min). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`); goals are formations. The context window is 400k; a fresh lead starts at about 25 %.

## State after lead-88 (Sonnet, 2026-12-13/14; the owner put the PC to sleep: stopped early on purpose)

- **Review range:** `b2b3c449..HEAD` (lead-87's range was reviewed). **Nothing of lead-88 is pushed**: `push-main.ps1` first (it runs CI's shell job in WSL, 7-10 min, because `shell/**` changed with RUY-1719).
- **Merged (gates green):** RUY-1714 (dev.ps1 waits on the process, STALLED watchdog), RUY-1719 (one hint resolver, `ControlState.resolveHints`, ADR-054 as built; full test 2818 passed). Docs commits: ADR-053/054/055 from the architect audit (lead-88 was the first since lead-82), the Home hint sentence in 04, the design-canvas rule in LEAD.md section 5 (RUY-1742 builds its lint), and the design session's commit `78310e9a` (canvas `docs/design/rom-door/`, 04 5.6, ADR-048 A12.4: no Session freeze; **the canvas was never viewed rendered: the owner should open https://claude.ai/artifact/6Tqfesk9SsMpdrFp6VnVUb**).
- **In flight, stopped when the PC went to sleep (worktrees keep the work; the builder agents are dead: redispatch a fresh Opus/Sonnet builder per ticket with the review findings, they are on the tickets):**
  - **RUY-1722** (VM checks; Changes Requested round 1: extract `fp_launch_dir` into `scripts/lib/vm-flatpak-rt.sh`, used by `mg_instance`, imageinst, duplicate-id; fix the layout lint). Worktree `D:\dev\RuyaOS-worktrees\RUY-1722`, branch `t/RUY-1722-vm-checks`: commit `bbb5f25a` (round 1, the security proof held on the VM: imageinst 32 PASS, duplicate-id 12, store-check 97) + `45f4b11c` (round 2 helper, one file `scripts/lib/vm-flatpak-rt.sh` still modified, uncommitted; the round's full test and the VM re-run were not done). Finish round 2, re-run the three on a VM, then `ruya-reviewer` delta, merge.
  - **RUY-1724** (shell client for RomsManage requests; Changes Requested round 1: a profile switch must answer queued foreign/non-admin requests `not-allowed`; `CountEntries` filter must marshal `as`). Worktree `D:\dev\RuyaOS-worktrees\RUY-1724`, branch `t/RUY-1724-manage-client`, 4 commits (last `508b16a9`); the builder had said "Tree clean. Full test." when stopped, so round 2 is probably complete: check the diff against the two findings, run `dev.ps1 test`, send to `ruya-reviewer` for the delta.
- **The VM was stopped** (it was image 0.0.118 on `work.qcow2`). `smoke-test.ps1 -Work -Audio -Keep` boots it again (SSH 127.0.0.1:2222). A stray `dev.ps1`/`ruya-shell` of a stopped builder may still be running: check `tasklist` before starting a gate.
- **Design session** (`RuyaOS ROM Door`) split RUY-1367 into **RUY-1736..1741** (all Backlog): 1736 manage confirm card (after 1724 and 1720 merge), 1737 shell client for ROM access requests, 1738 access card and picker, 1739 import preview API (`owner:lead`, hard: architect decision first, contract first), 1740 the import sheet (needs RUY-1492's pre-build read and 1739), 1741 Settings/Privacy ROM rows. Its comment on RUY-1367 has a stray "hmm" line; the "Split" comment and RUY-1740 carry the correction.
- **Owner decision made (2026-12-14):** nothing releases soon; the RomsManage door stays open on every image (RUY-1731 Done); the ADR-055 door-proof ledger (RUY-1726) is low priority, pre-release.

## Next, in order
1. `git status` (clean?), `push-main.ps1` (no `make-disk`/VM run during it).
2. Finish RUY-1724 and RUY-1722 round 2 (above), review, merge, gate. Then RUY-1723 (`vm-platform-check.sh manage`: every instance's process gone before the check calls it; needs a booted VM and an Opus builder, same file as 1722), then RUY-1720 (service side: tell the shell when anyone else answers; close a profile's requests at a switch; Opus), RUY-1686 (ADR-053 `app-extensions`; Opus).
3. Dispatch RUY-1742 (lint for design exports, simple) and 1733/1734 (hint resolver follow-ups), 1725 (vm-queue -Attach).
4. RUY-1739: dispatch `ruya-architect` for the import-preview contract before any 1740 work.
5. Next image: after 1722/1723/1686 merge (one image per batch).
6. Owner questions still open: Paper Plane server 0.38.0 upgrade; `worktree-done.ps1 -Leftovers -Remove` (leftover `RUY-1531`, `RUY-1581`, the `design-*` worktrees under `.claude\worktrees`); Turkish toast copy read (RUY-1716); open the ROM Door canvas.

## Concerns (ranked)
1. The open RomsManage door's in-sandbox proof is partial: `imageinst` now proven on the VM (not merged yet), `manage` from inside the sandbox (RUY-1723) and the `app-extensions` check (RUY-1686) are not.
2. `platform manage` host sections are load-sensitive with four lanes (RUY-1511, evidence added); a full `test` may fail on them under load: rerun with `VMT_JOBS=2` before judging.
3. Builders die together on a transient `API ENOTFOUND`; stopping a builder leaves its worktree edits (resume from the worktree).

## Process in lead-88
- Opus pre-review of RUY-1720 found it duplicated RUY-1367 and its references were wrong: the pre-review earns its cost on a ticket that says "plan with ...". The reviewer caught two real round-1 bugs in RUY-1724 that its host tests could not (a D-Bus type mismatch, a queue not re-judged at a profile switch): keep reading D-Bus code by hand in reviews. A reviewer that re-runs a VM check must be told the VM is free. `git` heredoc `python3 - <<EOF` hangs on this host (a Windows store stub): never use it.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-13 (lead-87) | 4013178b..HEAD | 6 merged (1704, 1390, 1712, 1709, 1711, 1678) | 5 blocking over 3 reviews (all fixed in round 2), 3 spec gaps (1 applied, 2 filed), 10 inbox tickets filed (1714-1723) | GREEN (gates: QML 2817 passed, 0 failed) | image 0.0.118: 18/22 pass; manage partial |
| 2026-12-14 (lead-88, stopped early) | b2b3c449..HEAD | 2 merged (1714, 1719); 1722, 1724 in round 2 | 2 reviews APPROVE, 2 CHANGES_REQUESTED (4 blocking), 1 design review (1 spec gap applied), architect audit (3 ADRs accepted, 8 tickets filed), 22 tickets filed (1724-1742) | GREEN (gate 1719: 2818 passed, 0 failed; 1714: builder's run reused) | 1722's VM runs (builder): imageinst 32, duplicate-id 12, store-check 97 on 0.0.118; reviewer re-ran imageinst: 32 PASS |
