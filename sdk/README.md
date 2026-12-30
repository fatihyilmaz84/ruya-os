# The RuyaOS developer SDK

One small C library that a game carries itself (ADR-072): the console never provides it, so a console update cannot change the copy your game was built with. What the console keeps stable are its D-Bus contracts and file formats, not this library's binary interface. **Experimental**: there is no promise before 1.0. The version is in [`VERSION`](VERSION) and in one line of each header, one for the whole SDK, and is not the console's API level (`RUYA_API_LEVEL`).

## The parts

Each part is one header and one source file, named `ruya-<part>`. Copy those two into your game (a part that talks to the console also needs `ruya-bus.c` and `ruya-bus.h`, which are internal), or build the whole library and link it. Every call is described in its header.

| Part | What it does | Guide |
|---|---|---|
| [`ruya-saves`](ruya-saves.h) | Save games and save states, whole or not at all, also when the power goes; no bus call, works the same off the console. Linux, C11, no dependency | [Saves and data](../docs/developers/saves-and-data.md) |
| [`ruya-roms`](ruya-roms.h), with `ruya-bus` | The player's ROMs: the one your app was started with, a pick, one game by its SHA-1s, a list, or a file by its path; each as fds and as a path an emulator core opens (cue, m3u, gdi). Linux with threads, libsystemd loaded at run time; on Windows only a file by its path | [ROMs](../docs/developers/roms.md#quick-start) |
| [`ruya-players`](ruya-players.h), with `ruya-bus` | Who is playing: up to four people with a seat, a colour and whether their controller is away, as a snapshot you update once per frame. Linux with threads, libsystemd loaded at run time; one "Player 1" on a PC and on Windows | [Who is playing](../docs/developers/players.md#quick-start) |
| [`ruya-input`](ruya-input.h) | Which player holds a controller: one call, 1 to 4, or 0 for not known. SDL or your engine reads the controllers. Linux, no dependency; 0 on a PC and on Windows | [Controller input](../docs/developers/controller-input.md) |
| [`ruya-lifecycle`](ruya-lifecycle.h), with `ruya-bus` | "Save now" when the console closes your game, "you were paused", "you are back": a snapshot you update once per frame, and one call that says you have saved. A `SIGTERM` can count too. Linux with threads, libsystemd loaded at run time; nothing ever happens on a PC and on Windows | [Full screen and lifecycle](../docs/developers/fullscreen-and-lifecycle.md#quick-start-save-when-you-are-closed) |

**C#** (Unity, Godot): copy [`csharp/Ruya.cs`](csharp/Ruya.cs) and ship `libruya.so` ([Engines](../docs/developers/engines.md)). Its test is `sh csharp/tests/test-csharp.sh` (a .NET 10 SDK, rustc and the developer mock), which fails on a call of the library that the file neither binds nor lists as left out.

Samples that use them: [hello-game](../samples/hello-game/README.md) (one save slot), [chip8](../samples/chip8/README.md) (a save state per ROM, saved when the console closes it), [rom-reader](../samples/rom-reader/README.md) (ROMs), [two-players](../samples/two-players/README.md) (who plays, and who holds which controller).

[`tools/test-pads.py`](tools/test-pads.py) connects two controllers to a Linux PC that has none: `sudo python3 tools/test-pads.py`.

## The rules of every part

- Names start with `ruya_<part>_`; the exception is what `ruya-roms` calls a ROM: the types `ruya_rom` and `ruya_rom_info`. The library exports `ruya_*` and nothing else.
- C11 and plain C types.
- A call that can fail returns 0 or more on success (the header says what 1 means), a negative errno on failure: test `< 0`. After an error every output pointer is NULL (a path buffer is the empty string). One exception: `ruya_input_seat` is never negative, because "not known" is all a game can use of an error.
- No callbacks: a game reads a snapshot with a revision, or asks for a result (start, poll once per frame, take).
- A call that waits says so in its header.
- No part touches a signal handler unless the game asks for it (`ruya_lifecycle_catch_sigterm`).
- The library holds no right and no secret: every rule stays in the console's service.
- Off the console a part answers harmlessly, and never keeps a game from starting: saves work, a ROM can come from a path, there is one "Player 1", the seat is 0, nobody closes or pauses the game. libsystemd is loaded at run time by the parts that need it (`ruya-roms`, `ruya-players`, `ruya-lifecycle`); without it they answer "not on RuyaOS" (`-ENOSYS` from `ruya-roms`). Outside Flatpak set `XDG_DATA_HOME` to your game's own folder, or two games share `saves/main`.
- The door parts and `ruya-input` also compile on Windows and answer "not on RuyaOS"; `ruya-saves` is Linux only for now.

## Build and test

```sh
make          # build/libruya.so.<version> (soname libruya.so.0) and build/libruya.a
make test     # Linux, a C and a C++ compiler, binutils, Python 3, dbus-daemon and libsystemd.so.0
make windows  # build/test-roms-path.exe, build/test-players-alone.exe, build/test-lifecycle-alone.exe and build/test-input.exe with mingw-w64: the parts that compile on Windows, and their tests
```

Simplest: link `build/libruya.a` with `-Isdk`. If you link the `.so`, install it into `/app/lib` yourself, or your Flatpak will not start.

`make test` compares the exported symbols with the headers, checks that every header's version line matches `VERSION`, loads the library and compiles and links each header in a C++ program (`tests/check-library.sh`), then runs each part's test. A new part is its header (with the experimental and version lines the others have), its source and its name in `PARTS` in the `Makefile`.

| Test | What it shows |
|---|---|
| `tests/test-saves.c` | Stands between `ruya-saves` and every system call, and ends the process, or lets the call fail, at each of them in turn; `tests/check-calls.sh` fails on a call that it, or `test-input.c`, does not see |
| `tests/run-cases.py`, `tests/case-tool.c` | The case files of the save format, [`api/saves/cases/`](../api/saves/cases/README.md), and the example of the guide, [`examples/saves.c`](examples/saves.c) |
| `tests/test-roms.c`, `tests/fake-door.h` | Every call of `ruya-roms` against a door of the test's own on a private bus, which answers late, wrongly, too much or not at all, keeps a question open as the console does, restarts and leaves; and against a bus that hangs up. `make test SANITIZE=thread` and `SANITIZE=address` run it with that sanitizer (after `make clean`) |
| `tests/test-players.c` | `ruya-players` against the same door: another person in a seat between two frames, a change while a call is on its way, answers that cannot be, every error, a freeze, a restart and a lost connection; also with `SANITIZE`. `tests/door-cases.h` is what the three door tests share |
| `tests/test-players-alone.c` | One "Player 1" without a console, on Linux and Windows; the guide's example, [`examples/players.c`](examples/players.c), is built and run with it |
| `tests/test-lifecycle.c` | `ruya-lifecycle` against the same door: saved early, late, twice and without a stop, a freeze and a restart in the middle of it, a lost connection, `SaveDone` when the library's own pace is used up, `SIGTERM` alone, before and after `Stopping` and beside a handler of the game, every error; also with `SANITIZE` |
| `tests/test-lifecycle-alone.c`, `tests/stop-example.sh` | Without a console nothing happens but a `SIGTERM` that was asked for, on Linux and Windows, and a forked child still ends on one; the guide's example, [`examples/lifecycle.c`](examples/lifecycle.c), is stopped by one, and goes on from its save |
| `tests/test-roms-path.c` | A ROM from a path, on Linux and Windows; the guide's example, [`examples/roms.c`](examples/roms.c), is built and run with it |
| `tests/test-rom-set.c` | The folder of links: a cue, an m3u and a gdi set whose members sit in different folders or were deleted after they were opened; the release leaves no fd and no folder, and follows no link |
| `tests/check-test-pads.py` | `tools/test-pads.py` on a `/dev/uinput` of the test's own: what its controllers declare and send, each command, a rumble's answer, and what it says when it cannot start |
| `tests/test-input.c`, `tests/seats.txt` | `ruya_input_seat` on devices of the test's own, behind each of its system calls: the words that the console writes (`seats.txt`, which a test of the console's input service writes too), and every other phys, address, path and error gives 0. On Windows: 0 |

`tests/temp-folder.h` gives a test a temporary folder and removes it, also when the test fails; the samples' tests use it too.

What the saves test shows: a process killed after any system call of a write or a delete leaves the old or the new save, whole; so does a power cut in a **model** of a disk, in which only what was `fsync`ed is sure to be there; and a full disk or a disk error at any call never costs the old save. What it cannot show: that a real disk keeps what it said it wrote. A drive that lies about its cache can lose any program's file.

## Licence

CC0 1.0 (`SPDX-License-Identifier: CC0-1.0`), so you can copy a part into your game without asking and without credit. To change it: [`LICENSE`](LICENSE) and the SPDX line of each file (`grep -rl SPDX-License-Identifier .`).
