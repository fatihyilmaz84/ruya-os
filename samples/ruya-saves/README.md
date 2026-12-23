# ruya-saves

Save games and save states for a game on RuyaOS: two C files that you copy into your game, `ruya-saves.c` and `ruya-saves.h` (CC0, C11, Linux, no dependency, no bus call; **experimental**). They write the [slot format](../../docs/developers/saves-and-data.md#the-slot-format-experimental), so that a write is whole or not at all, also when the power goes, and they work the same off the console. The guide is [Saves and data](../../docs/developers/saves-and-data.md); every call is described in `ruya-saves.h`.

Two samples build it from here: [hello-game](../hello-game/README.md) (one save slot, an autosave) and [chip8](../chip8/README.md) (a save state per ROM).

| File | What it is |
|---|---|
| `ruya-saves.c`, `ruya-saves.h` | The library. Copy these two |
| `ask-replace.c`, `ask-replace.h` | The question about a save that could not be loaded, "start again and replace it" or "keep it", for a game on SDL 3. Both samples ask it; copy it, or draw your own |
| `example.c` | The example the guide opens with |
| `tests/test-saves.c` | The library's test: it stands between the library and every system call, and ends the process, or lets the call fail, at each of them in turn |
| `tests/check-calls.sh` | Fails when the library calls the system in a way the test does not see |
| `tests/drive-question.h` | Plays a whole sample without a screen and answers its question with a virtual controller and with keys. The samples' own tests use it |
| `tests/run-cases.py`, `tests/case-tool.c` | Run the case files of the format, [`api/saves/cases/`](../../api/saves/cases/README.md) |

## Test

```sh
make test
```

It needs Linux, a C compiler, binutils and Python 3.

What the test shows: a process killed after any system call of a write or a delete leaves the old or the new save, whole; so does a power cut in a **model** of a disk, in which only what was `fsync`ed is sure to be there; and a full disk or a disk error at any call never costs the old save. What it cannot show: that a real disk keeps what it said it wrote. A drive that lies about its cache can lose any program's file.
