# ROM Reader

The smallest app that reads a ROM through the console's ROM door, `org.ruyaos.Platform1.Roms` (experimental, [ROMs](../../docs/developers/roms.md)), and a test that runs it off the console against the developer mock ([Testing and debugging](../../docs/developers/testing-and-debugging.md#testing-the-platform-api-off-the-console)). It has no window: it prints what it does. It ships no ROM; its test collection is a few words of text.

```sh
rom-reader --pick psx    # ask the player to pick one ROM of a system, then read it
rom-reader               # read what this instance holds already (the ROM it was started with)
rom-reader --held        # the same
```

For each entry it prints the record, then each member's name, size and SHA-1 read from its fd (of a dump behind a copier header, the record's `header`, the SHA-1 of the bytes after it) and whether they are as the record says, then the path an emulator core would open (`open this: ...`), and checks that every member opens by its name next to that path; last, the size and SHA-1 of every cover the records have, read from the fds `OpenRomArt` gives (up to 32 a call). Done with an entry, it closes its fds and removes that folder. It reads what is held once; [chip8](../chip8/README.md) shows how to wait for a ROM that is granted a moment after the start. Exit status 0, also when there is no ROM to read (no bus, no service, the player said no); 1 when a member does not read as its record says or the folder could not be made or removed.

| What the guide asks | Where it is here |
|---|---|
| Set up the `RomAccessResponse` match before `RequestRomAccess`; `cancelled` is every no | `request_pick` |
| One `ListRoms("held")` for every record | `list_held`, `read_record` |
| Duplicate each fd (close-on-exec) before the reply goes | `open_rom` |
| Read members from their fds, compare with the record | `read_entry`, `sha1_fd` |
| Ask for the box art in one call for up to 32 entries, only those whose `art` is not `""`; match the reply by entry id, cache by the token that came with it | `read_covers`, `read_some_covers` |
| Open a set by path: the first member, never canonicalised | `ruya_rom_materialise_set` in `src/ruya-rom-set.c`, used in `read_entry` |
| Done with the set: close the fds, remove the folder | `ruya_rom_release_set`, used in `read_entry` |
| Run on with no service, no bus or no permission | `call_failed`, `main` |

## The folder helper: copy it

`src/ruya-rom-set.c` and `src/ruya-rom-set.h` are meant to be copied into your app as they are: `ruya_rom_materialise_set()` turns `OpenRom`'s (name, fd) list into `$XDG_RUNTIME_DIR/ruya-roms/<entry-id>/`, one link per member to `/proc/self/fd/<fd>`, and gives you the first member's path (a set's descriptor, or the single file). `ruya_rom_release_set()` is the end: it closes those fds, then removes its links and the folder. The header says the rules; [ROMs](../../docs/developers/roms.md#opening-a-set-by-path) explains them. `tests/test-rom-set.c` is its test: members in different folders, and deleted after they were opened, for a cue, an m3u and a gdi set; and the release: no fd and no folder left, what the helper did not make is left alone, and no link is followed.

## Licence

CC0 1.0 (public domain, SPDX `CC0-1.0`): copy any file, change it, ship it, no attribution needed. See `LICENSE`.

## Build and test

On Linux, with a C compiler, `pkg-config`, sd-bus (`systemd-devel` on Fedora, `libsystemd-dev` on Debian and Ubuntu) and `dbus-run-session` (`dbus-daemon`). The test needs the mock from this repository, built once:

```sh
(cd ../../services && cargo build -p ruya-platform --features dev-mock --bin ruya-platform-mock)
make test
```

`make test` runs the folder helper's test (no bus), then the reader with no Platform service (it must say so and exit 0), then starts the mock on a private bus with `tests/scenario.json` and checks a pick answered "only this time" (`ruya-platform-mock answer once`), read whole and as its record says, with its cover; the same instance reading what it holds with `--held`, and with no argument; a wrong command line; a new cover (`ruya-platform-mock deliver-cover`) read under a new token; and another app that the player says no to (`answer deny`), which reads nothing and exits 0. It also reads a cue with 20 tracks, 21 files in one reply. The private bus (`tests/bus.conf`) passes as many fds in one message as the console's.

`make test-libraries` is `make test` and, for that cue, a small client on libdbus (`tests/bus-libdbus.c`) and one on QtDBus (`tests/bus-qtdbus.cpp`): with `max_fds` 16 both get `too-many-fds` and stay on the bus, with their limit raised they get the whole set. It needs a C++ compiler and both libraries' development files (`dbus-devel qt6-qtbase-devel gcc-c++` on Fedora, `libdbus-1-dev qt6-base-dev g++` on Debian and Ubuntu). [ROMs](../../docs/developers/roms.md#how-many-fds-your-connection-takes) says what your app must do with those libraries.

Another mock: `RUYA_PLATFORM_MOCK=<path> make test`.

As a Flatpak: `flatpak-builder` with `org.ruyaos.samples.RomReader.json` (its one permission is `--system-talk-name=org.ruyaos.Platform1`; the build runs the helper's test).
