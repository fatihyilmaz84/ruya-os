# Test-suite audit (RUY-1586, 2026-12-08)

Measured on the dev host (16 threads) with `dev.ps1 test` and `shots`, which now end with a `stage times` table
(every step, seconds, share). **No quiet baseline exists**: three builder lanes and the lead's image build ran the whole
time (sampled every 10 s: CPU 84 % average, about 20 compiler processes from other lanes). Numbers are "under three
lanes"; a quiet run was not possible and is not guessed. Raw logs: `output\test-run1.log`, `test-run2.log` (kept locally).

## 1. Stages of `test` (seconds)

| Stage | Cold worktree | Warm | Note |
|---|---|---|---|
| VM check lint | 836 | 679 | 27-42 % of the run; see below |
| Build shell | 840 | 4 | a new worktree builds from nothing |
| Rust tests | 535 | 280 | 196 test binaries, run one after another |
| Qt Quick tests | 332 | 407 | 128 files, 3 at a time |
| Rust clippy x2, deny, conformance | 201 | 28 | |
| RuyaKit modules, apps | 236 | 13 | |
| sound themes, test member lint, other lints (about 40 steps) | 160 | 190 | each under 50 s |
| **Total** | **3139** | **1607** | one fresh worktree costs about 25 min extra |

`shots`: 1278 s (398 screenshot tests in one process 1152 s, apps 122 s, build 3 s).

**VM check lint.** It grew with `test-vm-checks.sh` (180 lines and 19 s on Nov 9; 6,552 lines and 679-836 s now). 38
sections run 4 at a time: section times add up to 2,667 s, and the longest (platform-sandbox) is 665 s, so wall time is
bound by both. A counting shim on `python3` saw **17,536 python3 starts per run (1,901 s, 47 % of section time in
that run)**, 5,515 in platform-sandbox alone: every fake tool is a python process. One start costs 106 ms (455 ms
under load); `python3 -I` or `-P` costs 46 ms. A blind `-I` over all sites broke 427 checks (a fake needs something
`-I` removes), so the fix is per site or in-process fakes (RUY-1430), not a flag. The same 38 sections take **76 s on
GitHub's Linux runner**: the cost is Windows process creation. The lint's wall time cannot overlap anything: `test`
runs its stages one after another.

**GitHub CI is red on its VM check lint on 9 of the last 12 pushes** (reviewer's count; 1 cancelled, 2 green) (Dec 5-8: 2 to 5 FAIL lines, among them
serve_throttled, the x11 client, "SIGTERM ends it with status 0"): fixtures that pass on this host and fail on Linux.

## 2. Repeats per ticket

Builder `test` (cold 52 min, warm 27), then the merge gate runs the full `test` again unless main moved only in
`docs/*.md`: **55 of 65 logged gates (Nov 18-Dec 1) ran in full**, 10 reused the marker. The QML tests then run again per
push in WSL (`ci-shell-linux.sh`, 295 s plus a clean build, when `shell/**` changed) and on GitHub. So one pushed ticket
tests its QML four times and its VM lint three times. About 12 merges a day (50 in Dec 4-8): about 10 full gates a day
(about 270 machine-minutes). Merging four branches and gating once would cost about 3 gates: saves about 190 min/day.

## 3. Path-aware gate (map, not built)

Of 196 merges since Nov 24 (first-parent diffs): 50 % touch no Rust input (`services/`, `api/dbus/`,
`image/{security-baseline.json,play,rootfs}`, `samples/`), 33 % touch no VM-lint input (`scripts/`, `image/`,
`api/dbus/`, `samples/`, `.github/`, 8 services), 23 % touch no QML input (`shell/`, `apps/`, `api/dbus/`, `samples/`,
`scripts/{dev.ps1,lint-*}`). The one safe rule: a change to `api/dbus/**`, `image/security-baseline.json`,
`scripts/dev.ps1`, `scripts/lint-*`, `.github/**` or a path not in the map runs everything. Skipping saves about 88
(VM lint) + 66 (Rust) + 38 (QML) min/day at 24 runs a day. The mutation proof (revert-check over each input path)
belongs to the ticket that builds it.

## 4. Slow files

Top 15 files are 405 of 927 s of QML work (128 files, 2,718 tests). Per function (lightxml): `initTestCase` is 0 s,
process start 0.35 s per file (about 45 s in all), the median function 0.2-1 s: time is in many real cases, not setup. Single
heavy functions: tst_sounds fuzz 17.5 s, tst_pages every-page-focus 16 s, tst_activity 1000-session cap 11.9 s,
tst_battery_cluster narrow room 11.8 s (four shells). Literal `wait(N)`: 634 calls in 91 files, **at most 279 s** (an
upper bound: some are negative assertions that must wait); worst tst_wallpaper 21.8 s, tst_storage 14 s. Best case
about 35 s of wall per run: weak return, per-file tickets.

## 5. Flakes

Gate logs Nov 18-Dec 1: 3 red of 55 full gates (tst_apps icon load; VM lint; one text match). Ticket texts: sound
fuzz RUY-1579 (two reds in one gate), tst_whos_playing RUY-1576 (one), quickmenu hub RUY-1567 (Linux CI), shots
activation RUY-682 (none in this audit's shots run; `shots` retries it once, RUY-511). Red runs per flake in 30 days
cannot be read back: gate logs keep the last result per ticket and comments are not searchable by test name.
The flake this audit hit: `serve_throttled` in test-vm-checks.sh listens on the fixed port 18197, so two lanes running the
VM lint together collide (a 404 from a foreign server on the port; RUY-1430): the audit's third full run went red on it.

## 6. Shots

A queue exists: a mutex `Local\RuyaOS-shots` with a visible wait line. No stale `tst_ruyashell.exe` cleanup exists (a
killed run releases the mutex). A file filter exists: `shots tst_x` (236 screenshot functions in 76 files, found in
0.8 s). Builders can run it for the changed screens: a full run holds the desktop 21 min.

## Ranked findings (machine minutes a day; risk)

1. Reuse three lane worktrees, check out the next branch (about 300; low, disk shrinks too).
2. Path-aware gate (about 190; medium) and 3. batch merges, one gate (about 190; medium): they overlap.
4. VM lint: fewer python starts, then overlap with Rust and QML (about 150; low).
5. Rust test binaries in parallel (about 64; low-medium). 6. Builders run `shots tst_x`, the lead the full run
(about 100 desktop min; low). 7. Repair CI's VM check lint: red on most pushes now.
