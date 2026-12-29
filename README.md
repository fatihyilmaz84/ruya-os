# RuyaOS

An immutable, Fedora-bootc-based console OS for living-room PCs. It boots straight into a controller-first, cinematic Qt Quick shell for apps, media and games. Free and open source ([LICENSE.md](LICENSE.md)).

**Status:** in development, not released and not ready for daily use. The platform boots, updates and rolls back in a VM and on a test machine, and the shell, profiles, devices, store, Steam, `.play` game packages and the ROM door are built to different degrees. The phase plan with its exit criteria is in [docs/specs/00-overview.md](docs/specs/00-overview.md) section 6. Work is tracked in a ticket system (Paper Plane, project `RUY`), not in the repository: the old `docs/STATUS*.md` and `docs/tasks/` are a frozen archive.

## What is in the repository

| Path | What |
|---|---|
| `docs/specs/` | The specs. Start with [00-overview](docs/specs/00-overview.md): product, roadmap and the decisions (ADRs). Platform and image `01`, shell UX `02`, services and apps `03`, design system `04`, `.play` packages `05` |
| `docs/developers/` | **Build for RuyaOS:** the developer guide for people who make games and apps (start at its [README](docs/developers/README.md)), with samples in `samples/` (`hello-game`, `hello-play-native`, `hello-play-wine`, `chip8`, `rom-reader` and more) |
| `docs/design/` | Versioned copies of the Claude Design canvases the shell screens are drawn on ([README](docs/design/README.md)) |
| `docs/dev-setup.md` | Host setup, build, run, test, VM checks and update drills |
| `docs/LEAD.md`, `docs/LEAD-NOTES.md` | How the AI sessions are organised and the lead's handoff notes |
| `CLAUDE.md` | Rules for AI contributors (also read by humans); area rules in `shell/`, `services/` and `image/` |
| `api/dbus/` | The D-Bus contracts between the shell, the services and apps |
| `shell/` | `ruya-shell`: Qt 6 / QML console UI, with Qt Quick tests in `shell/tests/` and the app kit in `shell/kit/` |
| `services/` | Rust services and libraries (Cargo workspace): profiles, session, input, library, store, update, game data, the `Platform1` door for apps and more |
| `image/` | bootc Containerfile, build steps, rootfs overlay, Flatpak and system data |
| `sdk/` | The developer SDK: the small C library a game carries itself (saves, the ROM folder helper) |
| `samples/` | Sample apps and games used by the developer guide and the tests |
| `scripts/` | `dev.ps1` (the Windows dev loop), lints, and the image, disk, VM and smoke-test scripts (Linux) |

## How development runs

Development is done by AI sessions under one owner, each with a role: a lead (plans, reviews, merges), builders (one ticket each, in their own git worktree) and reviewers. The rules, the lead procedure and the quality gates are in [CLAUDE.md](CLAUDE.md) and [docs/LEAD.md](docs/LEAD.md). Human contributors should read `CLAUDE.md` too: the commit format, the tests that must pass and the security invariants apply to everyone.

## Build and run

**Windows dev loop** (Qt 6.10.3 MSVC and Visual Studio; setup in `docs/dev-setup.md`):

```powershell
.\scripts\dev.ps1 test    # everything that must pass before a commit; ends with ALL GREEN
.\scripts\dev.ps1 run     # the shell in a window, with mock services
```

**Image** (Linux or Podman Machine):

```bash
scripts/build.sh && scripts/make-disk.sh qcow2 && scripts/run-vm.sh
```

## Licence

See [LICENSE.md](LICENSE.md): it lists the licence of each part of the repository, with the texts in `LICENSES/`.
