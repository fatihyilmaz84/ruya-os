# The RuyaOS developer SDK

One small C library that a game carries itself (ADR-072): the console never provides it, so a console update cannot change the copy your game was built with. What the console keeps stable are its D-Bus contracts and file formats, not this library's binary interface. **Experimental**: there is no promise before 1.0. The version is in [`VERSION`](VERSION) and in one line of each header, one for the whole SDK, and is not the console's API level (`RUYA_API_LEVEL`).

## The parts

Each part is one header and one source file, named `ruya-<part>`. Copy those two into your game, or build the whole library and link it. Every call is described in its header.

| Part | What it does | Guide |
|---|---|---|
| [`ruya-saves`](ruya-saves.h) | Save games and save states, whole or not at all, also when the power goes; no bus call, works the same off the console. Linux, C11, no dependency | [Saves and data](../docs/developers/saves-and-data.md) |
| [`ruya-rom-set`](ruya-rom-set.h) | The fds of `OpenRom` as a folder an emulator core opens by path (cue, m3u, gdi). Linux, libc only | [ROMs](../docs/developers/roms.md#opening-a-set-by-path) |

Samples that use them: [hello-game](../samples/hello-game/README.md) (one save slot), [chip8](../samples/chip8/README.md) (a save state per ROM), [rom-reader](../samples/rom-reader/README.md) (ROMs).

## The rules of every part

- Names start with `ruya_<part>_` (`ruya-rom-set`'s calls are `ruya_rom_`). The library exports `ruya_*` and nothing else.
- C11 and plain C types.
- A call that can fail returns 0 or more on success (the header says what 1 means), a negative errno on failure: test `< 0`. After an error every output pointer is NULL (a path buffer is the empty string).
- No callbacks: a game reads a snapshot with a revision, or asks for a result.
- A call that waits says so in its header.
- The library holds no right and no secret: every rule stays in the console's service.
- Off the console a part answers harmlessly, and never keeps a game from starting: saves work, a ROM can come from a path, there is one "Player 1", the seat is 0. libsystemd is loaded at run time by the parts that need it (none yet); without it they answer "not on RuyaOS". Outside Flatpak set `XDG_DATA_HOME` to your game's own folder, or two games share `saves/main`.
- The door parts and `ruya-input` also compile on Windows and answer "not on RuyaOS"; `ruya-saves` is Linux only for now. Both parts build on Linux only today.

## Build and test

```sh
make          # build/libruya.so.<version> (soname libruya.so.0) and build/libruya.a
make test     # Linux, a C and a C++ compiler, binutils and Python 3
```

Simplest: link `build/libruya.a` with `-Isdk`. If you link the `.so`, install it into `/app/lib` yourself, or your Flatpak will not start.

`make test` compares the exported symbols with the headers, checks that every header's version line matches `VERSION`, loads the library and compiles and links each header in a C++ program (`tests/check-library.sh`), then runs each part's test. A new part is its header (with the experimental and version lines the others have), its source and its name in `PARTS` in the `Makefile`.

| Test | What it shows |
|---|---|
| `tests/test-saves.c` | Stands between `ruya-saves` and every system call, and ends the process, or lets the call fail, at each of them in turn; `tests/check-calls.sh` fails on a call it does not see |
| `tests/run-cases.py`, `tests/case-tool.c` | The case files of the save format, [`api/saves/cases/`](../api/saves/cases/README.md), and the example of the guide, [`examples/saves.c`](examples/saves.c) |
| `tests/test-rom-set.c` | A cue, an m3u and a gdi set whose members sit in different folders or were deleted after they were opened; the release leaves no fd and no folder, and follows no link |

`tests/temp-folder.h` gives a test a temporary folder and removes it, also when the test fails; the samples' tests use it too.

What the saves test shows: a process killed after any system call of a write or a delete leaves the old or the new save, whole; so does a power cut in a **model** of a disk, in which only what was `fsync`ed is sure to be there; and a full disk or a disk error at any call never costs the old save. What it cannot show: that a real disk keeps what it said it wrote. A drive that lies about its cache can lose any program's file.

## Licence

CC0 1.0 (`SPDX-License-Identifier: CC0-1.0`), so you can copy a part into your game without asking and without credit. To change it: [`LICENSE`](LICENSE) and the SPDX line of each file (`grep -rl SPDX-License-Identifier .`).
