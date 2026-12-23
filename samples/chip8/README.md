# CHIP-8

A tiny CHIP-8 emulator (about 350 lines of core, C, SDL3, CC0) that plays a ROM the player gives it through the console's ROM door, `org.ruyaos.Platform1.Roms` (experimental, [ROMs](../../docs/developers/roms.md)). It is the sample for **an emulator**: it asks for a ROM, plays it with a controller, keeps a save and leaves cleanly when the console stops it. The sample for an app that only reads a ROM is [rom-reader](../rom-reader/README.md); the one for a game is [hello-game](../hello-game/README.md). It ships **no ROM**: its test ROM is text in this folder, and it is never in the console's image.

```sh
chip8                # the ROM it was started with, else the player picks one (a card on the console)
chip8 --pick         # ask the player to pick one ROM of the system chip8
chip8 --held         # only the ROM it was started with
chip8 --rom PATH     # the ROM in that file (or /proc/self/fd/<n>), no bus at all: a .play port's ${rom}
chip8 --windowed     # a window instead of full screen; Esc quits (a test window)
chip8 --headless N   # no window: N frames of 60 Hz, a save, the display's hash; N = -1: until stopped
```

CHIP-8 is the system `chip8` of the console's `systems.toml` (the extension `.ch8`, no identification database). A `.ch8` file is one member, so `OpenRom` gives one fd; the program is at most 3584 bytes, and a larger file, an empty one or a set of several files is refused with a plain sentence.

| What the guide asks | Where it is here |
|---|---|
| Ask for a ROM (`pick`), set up the `RomAccessResponse` match first, `cancelled` is every no | `door_pick` in `src/door.c` |
| Take the ROM the app was started with: `ListRoms("held")`, then `OpenRom`. Started with nothing held, wait for the `HeldChanged` signal (experimental; the launch record may bind a few seconds after start), read the list again when it comes, and ask the player when 5 seconds pass without it (a launch without a ROM never gets the signal); the handler is set up before the first `ListRoms`, so a bind in between is not missed. Only "nothing held" goes on to ask: a held read that fails (`rate-limited`, `busy`, no answer) ends chip8 with its sentence | `door_held_wait`, `door_held`, `open_rom`, `get_rom` |
| `--rom PATH`: a port packaged as a `.play` gets its ROM as `${rom}`, an fd the console opened, so it reads a path and talks to nobody; its state is named by the file's CRC-32, the sample's own id ([hello-recomp](../hello-recomp/README.md)) | `door_file` in `src/door.c`, `main` |
| `hash` requests (ask for a ROM you know by its SHA-1) | not demonstrated: the sample does `pick` and held; see [ROMs](../../docs/developers/roms.md) |
| Read the member from its fd (never a path), refuse what does not fit | `open_rom` |
| Say a plain sentence when there is no ROM, then leave with exit 0 | `show_message` in `src/main.c` |
| Wait without freezing: the window keeps its events, the request is cancelled when the app is stopped | `keep_waiting`, `CancelRomAccess` in `door_pick` |
| A controller through SDL's gamepad API, hot-plug, dead zone; the keyboard only without a pad | `pad_keys`, `keyboard_keys`, `handle_pad_event` |
| Never handle the Guide button: the console pauses the game itself | nothing: it is not in the code |
| `Register`, save and `SaveDone` on `Stopping`, `Resume`, SIGTERM saves too | `lifecycle_register`, `on_lifecycle`, `lifecycle_save_done`, `on_term` |
| One save state per ROM, named by the SHA-1 of the ROM's record, with a `compat` id, through [`ruya-saves`](../ruya-saves/README.md) | `open_states`, `load_state`, `save_state` in `src/main.c`, `chip8_serialise` / `chip8_restore`, `read_sha1` in `src/door.c` |
| A freeze or a slow frame must not replay the game | `MAX_CATCH_UP` in `run_window` |

## The files

- `src/chip8.c`, `src/chip8.h`: the machine, a pure module (no SDL, no bus, no file, no clock): every instruction of the standard set, the timers, the 64 x 32 display, the font, and the save's serialise and restore. This is what the headless tests run.
- `src/door.c`, `src/door.h`: the ROM door's client. It is the part to copy into your own emulator; it is cut down from rom-reader (`request_pick`, `list_held`, `open_rom`) to one member read whole, so a sample stays self-contained. For a set of several files (a cue, an m3u) use rom-reader's `ruya_rom_materialise_set()` instead.
- `src/main.c`: the window, the controller, the sound, the lifecycle and the loops.
- `../ruya-saves/ruya-saves.c`, `ruya-saves.h`: the saves library, built from its own folder; copy the two files into your own emulator.
- `rom/test.ch8.hex`: the **test ROM**, CC0, written for this sample: the source is that file, a commented hex listing (one instruction per line, with its address). `tools/hex2bin.c` turns it into `tests/test.ch8` at build time; the binary is git-ignored, so no ROM is ever committed. It checks itself and draws the answers as digits (rows of the display: `8121 0E3F 9561`, `2145 6715 6970`, `A100 956`), then waits for a key and lets the player move a box with 2, 4, 6 and 8; key 5 beeps. It is not shipped in the image: `scripts/lint-dev-docs.ps1` fails when a `.ch8` file is anywhere under `image/`.
- `tests/test-core.c`: the machine's test. `tests/session.sh`, `tests/scenario.json`: the player against the developer mock.

## The controller

CHIP-8's keypad is 16 hex keys (`1 2 3 C / 4 5 6 D / 7 8 9 E / A 0 B F`). With a controller (`SDL_Gamepad`, a virtual Xbox pad on the console):

| Controller | Key | | Controller | Key |
|---|---|---|---|---|
| D-pad up, left stick up | 2 | | Left shoulder | 7 |
| D-pad left, left stick left | 4 | | Right shoulder | 9 |
| D-pad right, left stick right | 6 | | Left trigger | A |
| D-pad down, left stick down | 8 | | Right trigger | B |
| A (south) | 5 | | Back | C |
| B (east) | 0 | | Start | D |
| X (west) | 1 | | Left stick click | E |
| Y (north) | 3 | | Right stick click | F |

Without a controller the keyboard works as the usual CHIP-8 layout: `1 2 3 4 / Q W E R / A S D F / Z X C V` for the keypad above. With a controller the keys are ignored (outside a game the pad also types arrow keys).

## The choices ROMs disagree on (quirks)

The machine takes the common modern behaviour and each choice is tested in `tests/test-core.c`:

- `8XY6` and `8XYE` shift VX in place (VY is not read); `VF` is the bit shifted out.
- `8XY1`, `8XY2` and `8XY3` leave `VF` alone.
- `FX55` and `FX65` leave `I` where it was.
- `BNNN` jumps to `NNN + V0`.
- `FX1E` does not touch `VF`; `7XNN` has no carry.
- `DXYN` starts at `(VX mod 64, VY mod 32)` and cuts the sprite at the edge of the screen (no wrap); `VF` is 1 when a lit pixel went out. There is no wait for the frame.
- `FX0A` waits until a key is down (a key already held counts) and takes it at once.
- `0NNN` other than `00E0` and `00EE` is ignored; an instruction that does not exist, a return with nowhere to go and a 17th nested call stop the machine, which says so.
- Memory is 4096 bytes round: an access past the end wraps, it never leaves the array.
- 600 instructions a second (10 per 60 Hz frame); the timers count at 60 Hz; the beep sounds while the sound timer runs.

## Save

`$XDG_DATA_HOME/states/rom-<sha1>/resume/`, one slot per ROM. The SHA-1 is the one in the ROM's record (`hashes.sha1` of `ListRoms`), so a ROM that is deleted and imported again finds its state; the entry id would not do. With `--rom` there is no record, and the folder is `crc-<crc32>`, the sample's own id.

It is a **save state**, not a save: the whole machine (memory, registers, stack, timers, the random state and the screen) as this version lays it out. So it carries a `compat` id, `chip8-1`, and a build that lays the machine out in another way raises the number and does not load the old ones. [`ruya-saves`](../ruya-saves/README.md) writes it whole or not at all and keeps the one before it, which is used when the last one is damaged. It is written when the app is stopped (`Stopping`, SIGTERM or quitting), so closing and starting again goes on where the game was. A state that is there but cannot be loaded (another version saved it, it is damaged) is not written over: chip8 asks whether to start again and replace it, or to keep it and play without saving. With `--headless` nobody can answer, so it is kept.

## Licence

CC0 1.0 (public domain, SPDX `CC0-1.0`): copy any file, change it, ship it, no attribution needed. See `LICENSE`.

## Build and test

On Linux, with a C compiler, `pkg-config`, SDL3 (`SDL3-devel` on Fedora), sd-bus (`systemd-devel`) and `dbus-run-session` (`dbus-daemon`). The player's test needs the mock from this repository, built once:

```sh
(cd ../../services && cargo build -p ruya-platform --features dev-mock --bin ruya-platform-mock)
make test
```

`make test` builds the test ROM from its text, runs the machine's test (each instruction and quirk, the timers, the save and restore, the test ROM's digits and the display's hash after 60 frames, the box held at each edge with one whole box on screen after every frame), then the player headless with no Platform service (it says so and leaves with exit 0), and against the mock on a private bus: a pick answered "only this time" and the display's hash after 60 frames; the ROM it holds read again without asking, with its save restored; 30 frames, a stop and 30 more equal to 60 in one go; a damaged state falling back to the one before it, and a state of another version not loaded; `Stopping` answered with a save and `SaveDone`; SIGTERM saving; the player saying no; the app stopped before the player answered; nothing held; a launch with no ROM, which waits its 5 seconds and then asks the player; a launch whose ROM the mock grants late (`Launch`), which the app reads on `HeldChanged` and plays without asking; and a ROM that is too big, empty, a two-file set, or exactly the largest size. Another mock: `RUYA_PLATFORM_MOCK=<path> make test`.

As a Flatpak: `flatpak-builder` with `org.ruyaos.samples.Chip8.json` (it runs the machine's test; its permissions are the window, the controller, the sound and `--system-talk-name=org.ruyaos.Platform1`, nothing else; no file access).
