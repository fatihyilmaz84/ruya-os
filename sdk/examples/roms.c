/* SPDX-License-Identifier: CC0-1.0 */
/* The example the guide opens with: docs/developers/roms.md shows this file from the first #include on, and the docs
 * lint keeps the two equal. The ROM the player started the program with, or a file named on the command line.
 * `make test` builds it and runs it with a file. */
#include <stdio.h>
#include <string.h>

#include "ruya-roms.h"

static int play(const char *file)
{
    ruya_roms_ask *ask = NULL;
    ruya_rom *rom = NULL;
    const char *path = NULL;

    int r = file ? ruya_roms_from_path(file, &ask) : ruya_roms_started_or_pick("snes", &ask);
    while (r == 0)
        r = ruya_roms_wait(ask, 16); /* a game with a window: draw "Loading" and call ruya_roms_poll(ask) */
    if (r > 0)
        r = ruya_roms_take(ask, &rom);
    ruya_roms_ask_free(ask);

    if (r == 0)
        r = ruya_roms_path(rom, &path);
    if (r == 0)
        printf("example: play %s\n", path); /* core_load(path), and core_unload() before the close */
    else
        printf("example: no ROM (%s)\n", strerror(-r)); /* your start page; ask again only when a button is pressed */
    ruya_roms_close(rom);
    return r;
}

int main(int argc, char **argv)
{
    return play(argc > 1 ? argv[1] : NULL) < 0;
}
