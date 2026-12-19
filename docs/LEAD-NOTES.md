# Lead notes (handoff between lead sessions)

The procedure is in [`LEAD.md`](LEAD.md) (budgets, "Lead efficiency", the keep-alive rule: never 60 min without a model turn, Monitors of at most 29 min, re-armed; `lead-clock.ps1 -Seen` when the owner writes). **Rewrite this file at the end of every lead session**; keep it under about 6 KB. Paper Plane is the source of truth (http://192.168.178.164:8687, project `RUY`; tokens in `D:\dev\paperplane_tokens\ruyaos\`); goals are formations. Context window 400k; a fresh lead starts at about 25-30 %. Weekly usage 10 % on 2026-12-19 (resets 12-25 18:00 UTC). The Dell: `ssh -i ~/.ssh/ruyaos_dev root@192.168.178.109` (Git Bash), **image 0.0.124** (rollback 0.0.123); the owner's ROMs (Zelda 3 US, Sonic 3 & Knuckles) are imported in its ROM Manager.

**OWNER RULES NOW (2026-12-19):** ROM tickets first, at least two lanes, keep the session alive. One image per batch after its merges. New owner interest: open-source ports fed by the ROM Manager (RUY-1931 spike below); arcade sets (Sunset Riders, cheviman/sunset-port) need an architect ADR first (zip kept whole, identity by set name + member checksums, `requires.rom` for a set): ask the owner before filing it.

## State after lead-103 (Opus 5.5, 2026-12-19)

- **Pushed:** 756cdcc0 (GitHub CI green). **Not pushed:** eda94cb4 (ADR-048 A22), 7389ee27 (RUY-1809 merge), the RUY-1912 merge, c721ccaf (04 5.8 fixes), this handoff. Push with `.\scripts\push-main.ps1 *> output\push-main.log` and read the log (30-60 min).
- **Merged and Done:** RUY-1809 (mover.rs split: pending.rs, fsio.rs, testsupport.rs; gate GREEN 3192/0). **RUY-1912** (kit FilterBar/FilterChip/FilterSheet) merged with three APPROVEs; gate GREEN, Done, worktree removed.
- **In flight (Opus builders started by lead-103; their HANDOFFs went to lead-103's session):** **RUY-1899** (A18 b2, group_signed in helper and mover) in `D:\dev\RuyaOS-worktrees\RUY-1899`, branch t/RUY-1899-group-signed. Check the ticket's state and the branch's last commit: In Review -> dispatch `ruya-reviewer` (Opus; 1899 is complex). A builder with no commit and no HANDOFF -> resume it with SendMessage if it is still listed (ListAgents), else redispatch round 1 on the same worktree.
- **RUY-1931 spike Done (owner's ports):** Zelda 3 (snesrev, a first-start asset extraction) and Sonic 3 A.I.R. (a 22-line patch) built in a podman container on the Dell, packaged as local .play and launched from Games with the owner's ROMs through OpenRom. Dell-only workarounds: a flatpak override for Platform1 and root answering the ROM card. The gaps are RUY-1937 (high: .play has no Platform1 route; requires.rom not implemented) to 1941; owner decision RUY-1942 (shipping ports; recommendation: ship none). The files are in `D:\dev\recomp-spike\ruya-port\` (never in git).
- **Image 0.0.124** (main 756cdcc0, built from a detached worktree (removed); CHAIN OK, 133 min build, slow Fedora mirror). VM queue 11 PASS / 1 FAIL (RUY-1638 comment): `vm-kit-check.sh check` has no ruya-input/pad1 node, the same as on 0.0.122 -> **RUY-1936** (high). Dell degraded only by `bootloader-update.service` (Secure Boot CA 2023 missing in firmware; also 0.0.123; RUY-24 comment).
- **RUY-1873 answered:** ADR-048 **A22** (architect): playability is read through A17.3's DefaultApp (gains `playable b`), with no new edge. Split into RUY-1928 (Play answers no-app/unavailable, can go now) and RUY-1929 (after RUY-1817). RUY-1817 and RUY-1819 are amended by comments.
- **ROM chain next:** RUY-1899 (in flight) -> RUY-1871 (A20 part a, Opus) -> RUY-1918 (A21, Opus) -> RUY-1900 (A19 iso9660, Opus) -> 1901, 1903. Library filters: RUY-1913 (needs RUY-1880) -> 1915, 1916 -> 1914. Then RUY-1910, 1919 (ADR-058 fixtures), 1921 (lint-adr-refs), 1928.
- **Filed this session:** RUY-1923-1927 (lead-102 inbox), 1930 (fsio traits), 1932-1935 (RUY-1912 reviews), 1936 (kit pad1).
- **Worktree `...\RUY-1740`:** git no longer knows it; remove it with `worktree-done.ps1 -Leftovers -Remove`.
- **Open owner questions:** Paper Plane 0.38.0 upgrade; Turkish toast copy RUY-1716; RUY-1772; default store hosting RUY-65; 5a roadmap status not recorded in 00 section 6.

## Concerns (ranked)
1. **The harness's auto-mode check denied a builder's `git commit` twice** (RUY-1809, Sonnet; reason "Deception or Mistreatment of Humans" on an ordinary message). The lead does not commit after a denial without the owner, who approved it once for 1809. If it repeats, ask the owner, and look for a pattern (message text, `git add -A`).
2. The vm-kit-check pad1 failure recurs across images (RUY-1853, RUY-1936).
3. Gate time under lanes; RUY-1919 is the fix.
4. Spec lines of 36 KB conflict (ADR-059, RUY-1920).

## Process in lead-103
- The image was built from a detached worktree, so merges could continue during the 2.5 h build. `image-chain` then prints "at unknown" (WSL cannot read the worktree gitdir): cosmetic.
- The VM queue went to a Sonnet agent: lean, and it worked. Note: `vm-queue.ps1 -Checks` needs a real array (a comma list given to a child powershell is one string).
- Process: none enforced.

## Quality signals (earlier rows are in `git log -p docs/LEAD-NOTES.md`)

| Date | Range reviewed | Tasks | Findings (fixed / filed) | `dev.ps1 test` | VM |
|---|---|---|---|---|---|
| 2026-12-19 (lead-102) | 77f5e6fd..756cdcc0 | 1885, 1886, 1890, 1911, 1898, 1907 + A19-A21 | 0 blocking; 22 filed | gates GREEN | none |
| 2026-12-19 (lead-103) | 756cdcc0..HEAD | 1809, 1912 merged; 1931 spike Done; 1899 in flight; A22 | 0 blocking; 3 spec gaps fixed; 20 filed | gate 1809 GREEN 3192/0 | 0.0.124: 11 PASS / 1 FAIL (kit pad1) |
