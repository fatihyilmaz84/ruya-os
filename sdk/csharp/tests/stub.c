/* SPDX-License-Identifier: CC0-1.0 */
/* A libruya.so that lacks most calls, as an older one lacks a new one: it has what opens something, so that the test
 * of Ruya.cs can make every other call. With -DSTUB_ROM it can also give a ROM and a controller's seat. */
#include <stdlib.h>
#include <string.h>

int ruya_saves_open(const char *game, const void *options, void **saves)
{
    (void)game, (void)options;
    *saves = malloc(1);
    return 0;
}

int ruya_roms_from_path(const char *path, void **ask)
{
    (void)path;
    *ask = malloc(1);
    return 0;
}

/* A number Ruya.cs has no name for. */
int ruya_roms_pick(const char *system, void **ask)
{
    (void)system;
    *ask = NULL;
    return -99;
}

#ifdef STUB_ROM
int ruya_input_seat(const char *path)
{
    return path && strcmp(path, "/dev/input/event7") == 0 ? 3 : 0;
}

int ruya_roms_take(void *ask, void **rom)
{
    (void)ask;
    *rom = malloc(1);
    return 0;
}

const void *ruya_roms_info(const void *rom)
{
    static const char record[256]; /* a record that knows nothing */
    (void)rom;
    return record;
}
#endif
