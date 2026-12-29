# ROM Reader

The smallest app that reads a ROM through the console's ROM door with [`ruya-roms`](../../sdk/README.md) (experimental, [ROMs](../../docs/developers/roms.md)), and a test that runs it off the console against the developer mock ([Testing and debugging](../../docs/developers/testing-and-debugging.md#testing-the-platform-api-off-the-console)). It has no window: it prints what it does. It ships no ROM; its test collection is a few words of text.

```sh
rom-reader --pick psx    # ask the player to pick one ROM of a system, then read it
rom-reader               # read the ROM it was started with (it waits up to about 8 seconds for the console's word)
rom-reader --held        # the same
```

It prints the ROM's record, then each file's name, size and SHA-1 read from its fd (of a dump behind a copier header, the record's `header`, the SHA-1 of the bytes after it) and which file has the record's SHA-1 (of a set that is a data track or a disc, never the cue), then the path an emulator core would open (`open this: ...`), and checks that every file opens by its name next to that path. Then it closes the ROM, which removes that folder, and prints the size and SHA-1 of the ROM's cover, read from the fd `OpenRomArt` gives. Exit status 0, also when there is no ROM to read (no bus, no service, the player said no); 1 when a file does not read, none is as the record says, or the folder could not be made or removed.

| What the guide asks | Where it is here |
|---|---|
| Ask for a ROM, or take the one the app was started with; tell the reasons for none apart | `main`, `say_none` |
| Read the files from their fds, compare with the record | `read_members`, `sha1_fd` |
| Open a set by path: the first file, never canonicalised | `ruya_roms_path` in `read_rom`, `read_folder` |
| Done with the ROM: close it, and nothing of it stays | `ruya_roms_close` in `read_rom` |
| Ask for the box art in one call for up to 32 entries; match the reply by entry id, cache by the token that came with it. The library has no covers, so this is the sample's own sd-bus code | `read_covers` |

## Licence

CC0 1.0 (public domain, SPDX `CC0-1.0`): copy any file, change it, ship it, no attribution needed. See `LICENSE`.

## Build and test

On Linux, with a C compiler, `pkg-config`, sd-bus (`systemd-devel` on Fedora, `libsystemd-dev` on Debian and Ubuntu) and `dbus-run-session` (`dbus-daemon`). The test needs the mock from this repository, built once:

```sh
(cd ../../services && cargo build -p ruya-platform --features dev-mock --bin ruya-platform-mock)
make test
```

`make test` runs the reader with no Platform service (it must say so and exit 0), then starts the mock on a private bus with `tests/scenario.json` and checks a pick answered "only this time" (`ruya-platform-mock answer once`), read whole and with the record's SHA-1, with its cover; the same instance reading what it holds with `--held`, and with no argument; a wrong command line; the calls of `ruya-roms` the reader does not make, a ROM by its hash and the lists of a system and of everything (`tests/library-calls.c`); a new cover (`ruya-platform-mock deliver-cover`) read under a new token; and another app that the player says no to (`answer deny`), which reads nothing and exits 0. It also reads a cue with 20 tracks, 21 files in one reply. The private bus (`tests/bus.conf`) passes as many fds in one message as the console's.

`make test-libraries` is `make test` and, for that cue, a small client on libdbus (`tests/bus-libdbus.c`) and one on QtDBus (`tests/bus-qtdbus.cpp`): with `max_fds` 16 both get `too-many-fds` and stay on the bus, with their limit raised they get the whole set. It needs a C++ compiler and both libraries' development files (`dbus-devel qt6-qtbase-devel gcc-c++` on Fedora, `libdbus-1-dev qt6-base-dev g++` on Debian and Ubuntu). [ROMs](../../docs/developers/roms.md#how-many-fds-your-connection-takes) says what your app must do with those libraries.

Another mock: `RUYA_PLATFORM_MOCK=<path> make test`.

As a Flatpak: `flatpak-builder` with `org.example.RomReader.json` (its one permission is `--system-talk-name=org.ruyaos.Platform1`).
