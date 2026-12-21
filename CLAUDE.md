# RuyaOS — instructions for AI contributors

RuyaOS is an open-source, immutable (Fedora bootc) console OS for living-room PCs. It boots straight into a controller-first Qt Quick shell. You are continuing an existing codebase with recorded decisions. **Follow this file exactly.** Area rules live in `shell/CLAUDE.md`, `services/CLAUDE.md` and `image/CLAUDE.md` and load when you work there.

## Where the truth lives

**Paper Plane is the source of truth for all work (owner, 2026-11-12):** http://192.168.178.164:8687, project `RUY`. Tickets `RUY-n` hold tasks, state, order (`next`), Outcomes and verdicts; labels mark the lists (`inbox`, `blocker`, `owner-decision`, `vm-queue`, `dell`). **Never create or edit `docs/tasks/*.md` or `docs/STATUS*.md`** (frozen archive up to T-472). Access: the `mcp__paperplane-<role>__*` tools, else curl with `D:\dev\paperplane_tokens\ruyaos\ruy-<role>.token` (never print or commit a token). `helicopter.token` there is the lead's key to the ruyaos.org RO board (tickets the website needs).

| What | Where |
|---|---|
| Open work, order, NEXT, inbox, blockers, owner decisions, goals | Paper Plane (`summary`, `next`, `list label=...`; goals are formations, `Formation:` in `get`) |
| One task with its acceptance criteria; a finished task's Outcome | Its ticket (`get RUY-n`); old tasks also in the archive `docs/tasks/T-*.md` |
| Roles (owner, lead, architect, builder, reviewers), the lead procedure, lead handoff | `docs/LEAD.md`, `docs/LEAD-NOTES.md` |
| Product, architecture, decisions (ADRs) | `docs/specs/00-overview.md`; platform/image `01`, shell UX `02`, services/apps `03`, **design system `04`** (tokens, components, focus, copy) |
| Shell ↔ service contracts | `api/dbus/*.xml` |
| How to build/run on this machine | `docs/dev-setup.md`, `scripts/dev.ps1` |
| Shell how-tos (pages, settings rows, modals, text input, translations) | `shell/PATTERNS.md` |

## Session workflow (do every step, in order)

0. **Which session?** Lead: `docs/LEAD.md`. Planning: `docs/tasks/PLANNING.md`. A dispatched builder is the `ruya-builder` agent in its own worktree (`.claude/agents/ruya-builder.md`). A builder session the **owner starts directly** works in the main checkout with the builder token. Builders don't create tickets; follow-ups go to the lead (the HANDOFF's `inbox`), who files them.
1. **Orient** (direct sessions). Paper Plane `next` (the best Ready ticket you may claim). **One ticket per session**, unless it says it is small enough to pair.
   - `git status` shows changes you didn't make? Another session may be running: stop and tell the user.
   - Nothing Ready? Stop and say the backlog needs a planning session. Don't invent work.
2. **Read before coding:** the whole ticket (`get`: description and latest comments), the spec sections it links, the area `CLAUDE.md`s and the code you will change.
3. **Claim it** (`claim`: In Progress, assigned to you).
4. **Build within scope.** Implement exactly the ticket's Scope.
   - **Every follow-up** you notice (debt, flaky build, missing feature, spec gap) is one `inbox` line in your handover; one only in prose is lost. Exception, the **fold-in rule** (owner, 2026-12-21): fix it in your branch instead when it is in a file your branch already changes, about 30 lines or fewer, raises no design, contract or security question, and a test covers it; a separate commit, listed in the Outcome and HANDOFF as `folded:`.
   - Crossing the shell/service boundary: **D-Bus XML first**; mock, client and service follow it. Contracts are drafts until the first release: if the task needs it, extend the contract in the same commit (XML, service and tests, mock, client) and say so in the Outcome; never break behaviour other code relies on.
5. **Verify.**
   - `.\scripts\dev.ps1 test` must end with `ALL GREEN` (Qt Quick tests run **offscreen**; a red `test` is a real failure).
   - UI change: also `.\scripts\dev.ps1 shots` (GPU windows, an unlocked desktop: `TEST WINDOW LOST ACTIVATION` → re-run, never edit a test to suit the desktop). Read the changed screenshots in `output\shell-shots\review\` against the criteria and `04` §8; fix what you see.
   - Image builds: see Hard rules, **Host**.
6. **Document.**
   - Update every spec section whose behaviour changed (specs describe what the code does) and `docs/dev-setup.md` if commands changed.
   - The Outcome goes to the ticket: `move` it to **In Review** with `branch`, `commit` and `evidence` (a `Verified:` line: `host`, `host (vm pending: <check>)`, `vm`, `hw` or `unverified`), then a `comment` starting `Outcome:` (what was built, files, deviations). Blocked: `move` to Blocked with the reason. Only the lead moves a ticket to Done, after a recorded `approve`.
7. **Commit.** One commit per ticket (a small series is fine), format below, naming `RUY-n`. Dispatched builders commit on their branch; the lead merges. **Builders never push**; the lead pushes `main` with `scripts\push-main.ps1` (`LEAD.md`). `image/bib/config.toml` holds the dev SSH key and stays git-ignored.

## Definition of done (all must hold)

- [ ] Every acceptance criterion is met **and** checked by a test or a reviewed screenshot.
- [ ] `.\scripts\dev.ps1 test` → `ALL GREEN` (Hard rules: tests).
- [ ] New QML/C++ files are in `shell/CMakeLists.txt`; new strings use `qsTr()`; UI uses only existing design tokens and components (a missing one is an `inbox` line, `04` §8).
- [ ] Contracts, mocks, D-Bus clients and services agree (method names, argument order, status strings).
- [ ] The ticket's evidence, `Outcome:` comment and the specs are updated; what couldn't run here is marked **unverified**.

## Hard rules

- **Decisions.** ADRs marked *Accepted* in `00-overview.md` are binding. If a task seems to need a different decision, or a new owner-level one (legal, licensing, product scope, spending, publishing), don't decide: add a *Proposed* ADR, move the ticket to Blocked with the question (the lead files an `owner-decision` ticket), and stop.
- **Host.** Windows, with a Fedora 44 WSL distribution for image builds and QEMU (WHPX) for boot tests (`docs/dev-setup.md`). Never install system software or change system settings; `dnf` inside the WSL distribution is fine.
  - **VM checks (owner, 2026-11-03).** Linux-only behaviour gets a `scripts/vm-*-check.sh` (host fixtures in `test-vm-checks.sh`) and `Verified: host (vm pending: <check>)`. Builders run nothing else in WSL unless dispatched to: the fixtures run there through `dev.ps1 test`, `lint-vm-checks.ps1` and `revert-check.ps1 -Mode vmchecks` (RUY-1968, `Invoke-LinuxBash` in `scripts/lib-bash.ps1`; one-time setup in `docs/dev-setup.md`); the lead builds images (`image-chain.sh`) and runs the VM queue.
  - **Unverifiable here** (say so): real GPU numbers, controllers or audio in the VM, the shell over D-Bus outside the VM.
  - **The Dell is a pure test machine (owner, 2026-11-08/13):** the lead and its agents may do anything on it over SSH without asking and report it (`Dell: <what>`); the real fix goes into the code. Never the owner's PC; the SSH key stays out of the repo.
- **Tests are the spec's teeth.** Never weaken an assertion, add `skip()`, or delete a test to get green. If a test is wrong, fix it and say why in the Outcome.
- **Security invariants:**
  - PIN hashes never leave `ruya-profiles`.
  - No private keys or secrets in the repo or the image.
  - Nothing auto-runs from removable media.
  - Third-party apps run only in Flatpak sandboxes, never as root or as `ruya-shell`.
  - Services keep their systemd hardening.
  - Services reachable from a sandbox (Platform1) hold no capabilities; a privileged read for them goes through a bus-less helper that returns data, never a path (ADR-022 decision 4).
  - D-Bus policies stay restrictive: the shell and root only, plus exactly what `security-baseline.json` lists (enforced by `lint-bus-policies.ps1`): `method_callers` (per-method allow-lists for `ruya-link`, ADR-029, and `ruya-platform`, ADR-047), `public_bus_doors` (every user, `Platform1`'s public interfaces only, ADR-022) and `service_signals` (signal-only allows between services, exact interface and member, ADR-045).
- **Honesty in the log.** Tickets, comments and handoffs report what actually happened, failures and undone work included.

## Working style

- **You are the long-term maintainer of this codebase (owner, 2026-11-18 and 2026-11-22).** The clean, lasting design over the quick patch, no hacks or workarounds at any cost, one way to do a thing, code you touch left easier to change. **Never take a path you are not confident is right:** settle it first (a spike, the lead, the architect). When the owner, the lead or a ticket points the wrong way, say so plainly, with why and the better path.
- **Read lean, keep the chat alive (owner, 2026-12-06).** Everything you read is paid for again on every turn: read line ranges, filter long output (`| Select-String`), read only the screenshots your task changed, never the archives. The prompt cache lives one hour; a turn after it expired rewrites the whole context at about 40 times the price. So no session goes quiet for 60 minutes while it waits on background work (builds, agents, VM runs): wait with a Monitor or timeout of at most 29 minutes, re-arm it, and never end a turn to wait for the owner.
- **Small steps.** Build and run the relevant check (`dev.ps1 shell` or `rust`) after each meaningful change.
- **Copy existing patterns.** `ruya-profiles` (Rust), `shell/src/profiles` and `PinPad.qml` (shell) are the reference implementations; `shell/src/network` is the newest complete backend with a pane.
- **Ambiguity.** If a criterion reads two ways, take the reading closest to the spec and say so in the Outcome. Don't ask for routine technical choices.
- **Stuck** (the same failure after about 3 genuinely different attempts): get back to a green tree (`git stash` or revert), describe what you tried in a ticket comment, move it to Blocked, and commit nothing but docs if any. Never commit a red tree.
- **Stay in scope.** No unrelated refactors, dependency upgrades or reformatting; small follow-ups only by the fold-in rule (step 4).

## Commit messages

```
<area>: <imperative summary under 72 chars>      e.g. "shell: add page navigation framework (T-101)"

What changed and why, wrapped at 72 columns. Mention the task id.
Verification: dev.ps1 test ALL GREEN; screenshots reviewed (if UI).
Unverified: <anything Linux-only>, or "none".
```
Areas: `shell`, `services`, `image`, `api`, `docs`, `scripts`, `ci`. Add the attribution trailer your harness specifies.

## Environment pitfalls (learned the hard way)

- **Shells.** The PowerShell tool is **5.1** (no `&&`, no ternary); Git Bash is also available. `scripts\dev.ps1` already works around the quirks: use it. Commit messages: write a file, `git commit -F <file>` (5.1 can't pipe a here-string into `-F -`).
- **Host tools corrupt files** (reached `main` four times). Backslashes sent through Bash heredocs, `sed` or Python literals become control characters: **write text with backslashes (Windows paths, regex) with Write/Edit.** Python defaults to **cp1252**: pass `encoding="utf-8"`. `scripts/lint-text.ps1` (in `test`, CI and the `.githooks/pre-commit` hook) fails on invalid UTF-8, control characters and tabs in tracked files; run it before every commit.
- **Line endings.** Files that reach the Linux image stay LF (`.gitattributes`). Shell scripts need the exec bit: `git update-index --chmod=+x <file>`.
- **Mock services.** Off Linux the shell uses mocks. Mock profiles: Player One (admin, PIN 1234), Ada (no PIN), Sam (guest role).
