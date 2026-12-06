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
#define DOOR_MESSAGE 160

struct door_rom {
    char id[33]; /* the entry id, 32 lowercase hex: the key of its save */
    uint8_t bytes[DOOR_MAX_BYTES];
    size_t len;
};

/* Called about every 100 ms while the player has not answered: 0 gives up (the request is
 * cancelled and the answer is "stopped"). It is where a window keeps its events and its text. */
typedef int (*door_keep_waiting)(void *arg);

/* Asks the player to pick one ROM of `system` (a systems.toml id) and reads it. */
int door_pick(sd_bus *bus, const char *system, door_keep_waiting keep, void *arg, struct door_rom *rom,
              char *message, size_t cap);

/* door_held's answer when the console lists no ROM of the system: `message` says so. The grant of a
 * ROM the player started the app with may be bound shortly after the app starts, so a caller that
 * was launched asks again a few times before it asks the player (src/main.c). */
#define DOOR_NOTHING_HELD 2

/* Reads the ROM of `system` this instance holds already (the one a player started it with). 0,
 * DOOR_NOTHING_HELD, or 1 for every other failure. */
int door_held(sd_bus *bus, const char *system, struct door_rom *rom, char *message, size_t cap);

#endif
