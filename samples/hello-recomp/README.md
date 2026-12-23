# Hello Recomp

The sample for **a port that plays the player's own copy of a game**, packaged as a local `.play` ([ADR-039](../../docs/specs/00-overview.md), [Ports that need the player's ROM](../../docs/developers/play-packages.md#ports-that-need-the-players-rom)). The port here is [chip8](../chip8/README.md), a CHIP-8 player, and the "game" is chip8's CC0 test program. The package holds **no game data**: `requires.rom` names the one program it accepts (by SHA-1) and the console hands the player's own copy to the port as `${rom}`.

| What it shows | Where |
|---|---|
| `requires.rom`: the system, the name the console shows ("Needs your copy of ...") and the dump it supports (its SHA-1, a label, its size) | `package/play.json` |
| `${rom}` in the command: the console opens the player's copy and passes it as `/proc/self/fd/<n>` | `run.command`, `chip8 --rom` |
| The one permission it brings: `inspect` prints "Asks for your own copy of a game [low]" (on the console it is the one line `[System Bus Policy] org.ruyaos.Platform1=talk`, which comes from `requires.rom` being present, not from the port calling the bus) | `inspect` |
| No ROM in the package; the payload is built from `../chip8/src` | `build.sh` |

The conformance test is `services/ruya-pack/tests/samples.rs` (`the_recomp_sample_*`): it builds the package and checks what `inspect` prints and that `requires.rom` is the ROM door's one request.

## Build a port on your PC and play it on your console

This is the whole way for any port you build yourself (RuyaOS ships no third-party ports and names or links none; bring your own port and your own copy of the game). Here the port is chip8 and the game is its test program.

1. **Build the port.** On Linux with a C compiler and SDL3 and systemd development files (Fedora: `sudo dnf install gcc SDL3-devel systemd-devel pkgconf make`), and `ruya-pack` on the PATH (`cargo build -p ruya-pack` in `services/`):

   ```sh
   ./build.sh                  # compiles package/payload/chip8, then builds hello-recomp.play.zip
   ./build.sh --payload-only   # compile only
   ```

   Your own port: put its binary in `package/payload/`, set `requires.rom` (system, its name, the dumps it plays by SHA-1: [which hash to list](../../docs/developers/play-packages.md#which-hash-to-list)) and `run.command` (with `${rom}`) in `package/play.json`, and build with `ruya-pack build`.
2. **Check it.** `ruya-pack inspect hello-recomp.play.zip` prints `needs your copy of: ...` and "Asks for your own copy of a game [low]" among the permissions. Signing is optional on your own console: `ruya-pack keygen mykey` and `ruya-pack sign hello-recomp.play.zip --key mykey.key` (never commit a key).
3. **Get your copy of the game.** For this sample, build the test program from its text: `make -C ../chip8 tests/test.ch8` (418 bytes, SHA-1 `8934c031e251c4b3089ded14842e59a816a1a843`). For a real port: your own dump of a game you own; its SHA-1 must be one the package lists.
4. **Put both on a USB stick:** the `.play.zip` and the game file.
5. **Install the port.** On the console plug the stick in and open Settings, Storage, Install from USB, pick the package and install it. An unsigned package needs **developer mode** (Settings, System, admins only).
6. **Import your copy.** Open the ROM Manager and choose Import from USB: pick the stick, look at the preview (a `.ch8` file is CHIP-8) and import. Your copy is now in the collection.
7. **Play it.** Start it from Games: until a matching copy is in the collection its page says "It plays your own copy of ... Import it from a USB drive."; with one it says "Uses your copy of ...", and Play asks you once whether the port may use it, then starts the port with your copy.

`vm-play-check.sh rom-door` checks step 7 on an image (RUY-1973); it does not run steps 5 and 6 (it installs the package through `incoming/` and seeds the copy as root: no USB install or import runs). The port reads your copy from the fd the console opened and keeps its save state in `$XDG_DATA_HOME/states/` like any `.play` game.

## Layout

```
package/            what is committed
  play.json
  art/icon.png, art/hero.png
package/payload/    NOT committed: build.sh puts the compiled port here
build.sh            compile the port, then build the zip with ruya-pack
make-art.py         draws the two PNGs (uses ../hello-play-native/make-art.py's drawing code)
```

No binary is committed. The tests copy `package/` to a scratch folder, write a stand-in file where the compiled port goes and run `ruya-pack build` and `inspect` on it, so they need no compiler.

## Licence

CC0 1.0 (public domain, SPDX `CC0-1.0`); see `LICENSE`.
