# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; autonomous after an hour without the owner (`scripts\lead-clock.ps1`); builders run nothing in WSL; check D: before dispatching (4b.2); clean up every merged worktree with `scripts\worktree-done.ps1`; complex and hard tickets get an Opus pre-build and code review**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them).

## State after lead-63 (Opus, 2026-12-04; owner: "focus on the ROM Manager, prioritize its tickets")

- **Weekly plan reset 2026-12-04 18:00 UTC** (4 % used at handoff). Full lanes allowed again.
- **ROM Manager order set in Paper Plane** (sort_order 1-22 on formation RUY-1149): 1445, 1418, 1450, 1414, 1449, the spikes, 1384, 1403, Kit-1..4, RM-0..4, 1390, 1416, 1415, 1406, 1368, 1421.
- **Spikes done on the Dell (all hw, Opus agents):** RUY-1385 (import permissions: three image defects, fix = RUY-1449), RUY-1391 (image Flatpak installation works; app-path admission can be impersonated), RUY-109 (Fedora KDE6Platform//f44, extension per app, ui.json, evdev pads, in-kit OSK; prototype kept outside the repo in `D:\dev\ruyaos-spikes\RUY-109`).
- **ADRs committed:** ADR-048 **A15** (architect: launch-bound identity, sandbox boundary; tickets 1451-1457, RUY-1368/1390 rewrites asked in comments), ADR-015 **A2** (lead: the runtime extension as measured).
- **main was red** on `cargo deny` (yanked pin-project-lite): fixed in c57ea8ce (lock 0.2.19). The full gate before it: everything else green (1132 s). No green gate on c57ea8ce/e3c78cc5 yet.
- **Range lead-63:** dae3a965..HEAD. Paper Plane `changes` cursor: 13616.

**Merged: RUY-1414** (PW-2: LaunchItem rom:<id>, A13.3 consent rule, one launch turn, one GrantLaunch seat `lifecycle::grant_launch`; Opus APPROVE, API review notes fixed in review e2687259; gate green on the builder's run + docs; inbox 1458-1461; vm-queue `vm-platform-check.sh romlaunch`). D: 51 GB free with three Rust lanes open.

## In flight (worktrees under D:\dev\RuyaOS-worktrees, dispatched by lead-63)
| Ticket | Branch | Builder | Next step |
|---|---|---|---|
| RUY-1418 ID-1a identification | t/RUY-1418-id1a-identification | Opus | HANDOFF -> ruya-reviewer (Opus) + ruya-api-reviewer (public-API) |
| RUY-1449 import ACL/staging | t/RUY-1449-import-acl-staging | Sonnet | ruya-reviewer; security-relevant unit change, Opus reviewer |
| RUY-1445 sevenz 0.27 + Rust 1.93 | t/RUY-1445-sevenz-027 | Opus | ruya-reviewer (Opus); merge it FIRST or LAST knowing the toolchain bump makes other branches' clippy run on 1.93 |
RUY-1418 and RUY-1449 start from dae3a965 (before the lock fix): they must merge main. If this session ended before their HANDOFFs, read each ticket's Outcome and the branch's last commit, then send it to review.

## Do first
1. Each lane above: review, merge, merge-gate, `worktree-done.ps1`, vm-queue comments (`vm-romfetch-check.sh ident`, `vm-platform-check.sh romlaunch`, `vm-roms-check.sh` new mode, `vm-roms-check.sh import`).
2. **Owner decided RUY-1451: (a)** (2026-12-04): sandbox escapes withdrawn console-wide, no re-grant (A15.2 updated). RUY-1452 gives the deny list, RUY-1456 enforces it.
3. Next ROM Manager steps: spike RUY-1452 (lead, Dell: escapes, instance-id route, what `extra-args` holds for Session1's `--device=input`, see RUY-1457 comment); DS-1 RUY-1403 (design, lead); Kit-1 RUY-1404 (Opus pre-build review, runs alone in shell/qml; RUY-109 findings in its comment); RUY-1450 ID-1b needs its acceptance criteria written (findings listed in it); RUY-1384 after 1449 (and the job folder mkdir + fchmod 0770 from RUY-1385).
4. Image: after the four lanes merge, build an image (0.0.114) and run the VM queue; A15/A2 facts were simulated read-only /usr, not composefs.

## Concerns (ranked)
1. A15: until RUY-1451/1456 land, any app holding session-bus or Flatpak talk can act as any app of its profile (launch grants, manager door). The door stays closed (RUY-1390).
2. Load-sensitive QML tests (RUY-1447, 1448 inbox).
3. The Dell: transient usr-overlay until reboot; a spike's unfiltered `flatpak update` partly updated system Flathub apps; DS4 seated as p1's player 1.
4. Instruction budgets still over (root CLAUDE.md 10.9 KB, shell/CLAUDE.md 7.6 KB); next architect general audit around lead-64.

## Process in lead-63
- **Worked:** spikes delegated to Opus agents with full Dell rights and a 40-line report cap: three spikes answered in about 30 min each; Opus pre-build reviews again reshaped every complex ticket (1418 split, 1414 consent rule and launch turn, 1445 to 0.27 plus toolchain).
- **Mistakes:** I first sent the 1418 review grep over the whole tree (stalled); a Paper Plane `create` batch failed on an owner-decision ticket without criteria (needs `override`).
- Process: none changed in LEAD.md.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-04 (lead-63) | dae3a965..HEAD | 1 merged (1414); 3 in flight (1418, 1449, 1445); 3 spikes done (109, 1385, 1391) | A15 + A2 ADRs; 14 tickets filed (1449-1461); owner chose RUY-1451 (a); main deny red fixed | 1 gate: all green but cargo deny (yank), fixed | Dell spikes only |
| 2026-12-01 (lead-62) | bb80744f..HEAD | 2 merged (1287, 1429) | 0 blocking; 2 inbox filed (1447, 1448) | 2638 QML, 0 failed (1 gate) | none run |
| 2026-12-01 (lead-61) | 350f257e..HEAD | 4 merged (1428, 1435, 1436, 1423) | 0 blocking; 8 inbox filed (1439-1446) | 2638 QML, 0 failed (2 gates) | image 0.0.113 built; Dell updated |
