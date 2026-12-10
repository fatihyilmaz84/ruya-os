# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (**Budgets and "Lead efficiency": hand off at 50-60 % context; no no-op turns; keep the chat alive (root `CLAUDE.md`: never quiet for 60 min, Monitors of at most 29 min, re-armed); builders run nothing in WSL; check D: before dispatching (4b.2); clean up merged worktrees with `scripts\worktree-done.ps1` or reuse them with `scripts\worktree-reuse.ps1`; complex and hard tickets get an Opus pre-build and code review; one image per batch, after its merges**). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`). **Goals are formations** (`formation` lists them). **The context window is 400k** (50 % = 200k); a fresh lead starts at about 25 %.

## State after lead-79 (Sonnet, 2026-12-10; owner: "more lanes", "more space on D"; handed off at 76 % context, too late: hand off at 50 %)

- **Review range:** d7df59d1..HEAD. **Paper Plane `changes` cursor:** 14945 (read from there).
- **Pushed (900f9683):** RUY-1651 (serde bump), RUY-1652 (mock starts a fresh instance after `Fire ended`; WSL conformance 33/33 + chip8 ok), RUY-1642 (fixtures off `org.ruyaos.*`, lint rule 1b4 + `scripts/vm-first-party-ids.txt`).
- **Merged and Done (gate #4 GREEN; RUY-1646 merged after it, `push-main.ps1` runs the one full test; if `git status -sb` says origin/main is behind, run it):** RUY-1643 (the `ruyaos` Flatpak installation: pre-stage in `scripts/lib-flatpak-repo.sh` + stages `flatpak-platform`/`first-party`; Opus APPROVE round 2; WSL gate of both stages PASSED: 4 refs, delta 111 paths 6.5M) with four lead `review:` commits (mode-normalised copy of the repo because /mnt/d shows every file 0777; allow-list entries RomManager/Platform; `fixture_ns`; the key hashes the script by `BASH_SOURCE`), and RUY-1654 (hello-game is `org.example.HelloGame`; blocks RUY-1644). Gates 1-3 were red on VM-check lint only (see Process).
- **RUY-1646 (merged, Done):** the mock's `launch` subcommand; the lead read the diff; a clean `fedora:44` container run of `ci-samples-linux.sh` with the new dnf line (no `systemd`) is GREEN (chip8 ok, conformance 33/33). Its worktree `RUY-1634` is free.
- **Next (ROM path to the console):** the lead measures RUY-1368 D after 1643 is Done: one full `scripts/build.sh` (the pre-stage reuses the SDK volume `ruyaos-flatpak-sdk-*`; the first run took 55 min), `podman history` (the two COPY layers), the image delta, the CI image job's disk and 90 min timeout; then the VM run (RUY-1638 queue + every renamed fixture check + `vm-sample-check`). Then dispatch **RUY-1644** (flip `installation_for`; Opus pre-review first), **RUY-1457**, **RUY-1390**.
- **Inbox lines still to file** (from the 1643 Opus review): a second first-party app (install the built extension before `add-build-extensions`), GL for image apps on NVIDIA, CI image job (timeout 90 min, bwrap under rootless `--privileged`, narrow `--privileged`), reproducible layers (`SOURCE_DATE_EPOCH`), bind mount `rw=true` only if a pull ever needs it. Filed this session: RUY-1653 (`cargo deny fetch`), 1655 (spikes), 1656 (`dev.ps1 test >` loses verdict lines). RUY-1639 has no criteria yet.
- **Worktrees:** `RUY-1611` (1643, merged), `RUY-1454` (1654, merged), `RUY-1642` (merged), `RUY-1634` (1646, merged), `image-0.0.116` (old), two `.claude/worktrees/*` design pads (not mine). Remove or reuse the merged ones. D: 50 GB free; `services\target-samples` in the main checkout is a leftover (git-ignored).
- **Owner decisions open (unchanged):** upgrade the Paper Plane server to 0.38.0; WSL vhdx off the USB drive (RUY-957); kill old `python3.exe -` stubs and `worktree-done.ps1 -Leftovers -Remove` for RUY-1531 / RUY-1581 (classifier denies the lead).

## Concerns (ranked)
1. 1643's first full image build and the VM check (composefs read-only, SELinux, override reach) are the long pole of the ROM Manager's path to the console.
2. Weekly plan 70 % at 12:27 UTC (limit rule): one lane at a time next session; the 5-hour window resets often.
3. A full gate costs about 26 min (VM check lint 9 min): three red gates cost 80 min this session.
4. Gates flake under load (RUY-1637, 1628, 682, 1576). Sleep rule not Dell-verified (RUY-1619, 1620). Root `CLAUDE.md` about 10.9 KB (budget 10).

## Process in lead-79
- **Run `scripts\lint-vm-checks.ps1` on a builder's branch that touches `test-vm-checks.sh` before merging** (rule 1b4 and the one-constant rule caught three things after the merge, 26 min per gate). `VMT_SECTION=<name>` cannot be run by hand: it ran the whole file.
- **A container started from WSL with `-v "$PWD:/src"` mounted the launch directory (the main checkout), not the worktree, and built samples into it (it broke `ruya-pack`'s samples test once).** Use a literal path (`git archive` into `/root/<x>`), never run `ci-samples-linux.sh` in the main checkout.
- A builder's repo built on `/mnt/d` has every mode 0777: anything that asserts modes must normalise a copy first.
- The Opus pre-review comment on a hard ticket (1643) prevented most rework; the gate in WSL still found two real faults (bwrap in `podman build`, the 0777 modes): keep running it before the review.

## Quality signals (one row per lead session)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-10 (lead-79) | d7df59d1..HEAD | 5 merged (1651, 1652, 1642, 1643, 1654), 1646 in review | 1 blocking (1652 conformance case) fixed; 1643 gate faults (bwrap, 0777) fixed by round 2 and 4 lead commits; 5 filed (1653-1656) | GREEN 2736 (1651, 1652, 1642); 3 red gates on lint, 4th pending | none (image not built) |
| 2026-12-09 (lead-78) | c61fefc3..HEAD | 5 merged (1588, 1641, 1630, 1634, 1640), 1643 in review | 1 blocking + 1 lead-found, fixed; about 12 filed | GREEN 2735/2736 | none |
