/* SPDX-License-Identifier: CC0-1.0 */
/*
 * The ROM door's client for a single-file emulator (org.ruyaos.Platform1.Roms, experimental): ask
 * the player for one ROM of a system, or take the one the app was started with, and read its bytes
 * from the fd the console opened. Copy this file with door.c into your emulator; the guide is
 * docs/developers/roms.md. The calls are samples/rom-reader's (request_pick, list_held, open_rom),
 * cut down to one member read whole.
 *
 * A function returns 0 with the ROM, or 1 with `message` set to a plain sentence the player can
 * read (no service, the player chose nothing, the ROM is not a single small file...). Nothing here
 * prints or opens a window: the caller shows the sentence.
 */
#ifndef CHIP8_DOOR_H
#define CHIP8_DOOR_H

#include <stddef.h>
#include <stdint.h>

#include <systemd/sd-bus.h>

#define DOOR_MAX_BYTES 3584 /* what is left of CHIP-8's 4096 bytes after 0x200 */
#define DOOR_MAX_FDS 128 /* the largest set there is: sd-bus takes any number of fds in one message */
#define DOOR_MESSAGE 160

struct door_rom {
    char id[33];     /* the entry id, 32 lowercase hex: what OpenRom takes. It is random, so never the
                      * name of a save: a ROM deleted and imported again gets another one */
    char sha1[41];   /* the record's hashes.sha1: the name of its saves; "" for a ROM from a path */
    char title[256]; /* the record's title */
    uint8_t bytes[DOOR_MAX_BYTES];
    size_t len;
};

/* Reads the ROM from a path (a file, or /proc/self/fd/<n>, which is how the launcher hands a port
 * its ${rom}: docs/developers/roms.md). No bus: 0 with the bytes in `rom` (which has no record then),
 * or 1 with `message` saying why it cannot be played (cannot open it, too big, empty). */
int door_file(const char *path, struct door_rom *rom, char *message, size_t cap);

/* Called about every 100 ms while the player has not answered: 0 gives up (the request is
 * cancelled and the answer is "stopped"). It is where a window keeps its events and its text. */
typedef int (*door_keep_waiting)(void *arg);

/* Asks the player to pick one ROM of `system` (a systems.toml id) and reads it. */
int door_pick(sd_bus *bus, const char *system, door_keep_waiting keep, void *arg, struct door_rom *rom,
              char *message, size_t cap);

/* door_held's answer when the console lists no ROM of the system: `message` says so. The grant of a
 * ROM the player started the app with may be bound shortly after the app starts (the console
 * then sends Roms.HeldChanged), so a caller that was launched waits for it with door_held_wait
 * before it asks the player (src/main.c). */
#define DOOR_NOTHING_HELD 2

/* Reads the ROM of `system` this instance holds already (the one a player started it with). 0,
 * DOOR_NOTHING_HELD, or 1 for every other failure. */
int door_held(sd_bus *bus, const char *system, struct door_rom *rom, char *message, size_t cap);

/* The ROM of `system` this instance was started with, waiting for the console to grant it. It sets
 * up the HeldChanged handler first (so a record that binds between the two calls is not missed),
 * reads the held list once and, while that holds nothing of `system`, waits at most `wait_ms` and
 * reads it again each time the console says (Roms.HeldChanged) that the instance holds more. A
 * launch without a ROM, or an app started some other way, never gets the signal: the wait then
 * ends with DOOR_NOTHING_HELD and the caller asks the player (door_pick). Returns 0 with the ROM,
 * DOOR_NOTHING_HELD when `wait_ms` passed with nothing held, or 1 for every other failure and
 * when `keep` gave up. `keep` is called first right after the first read found nothing, then
 * every 100 ms or so; 0 gives up. */
int door_held_wait(sd_bus *bus, const char *system, unsigned wait_ms, door_keep_waiting keep, void *arg,
                   struct door_rom *rom, char *message, size_t cap);

#endif
