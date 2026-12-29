/* SPDX-License-Identifier: CC0-1.0 */
/*
 * The calls of ruya-roms that rom-reader does not make, against the developer mock, which runs the console's own door
 * (tests/session.sh). Exit 1 when there is no answer, or none that is right.
 *
 *     library-calls hash <system> <sha1>...
 *     library-calls list|ask-list <system>|all       ask-list may ask the player
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ruya-roms.h"

static void say_rom(const ruya_rom_info *info)
{
    printf("rom %s %s sha1 %s", info->id, info->system, info->sha1 ? info->sha1 : "(none)");
}

static int say_list(ruya_roms_ask *ask)
{
    ruya_rom_info *list = NULL;
    size_t count = 0;
    int r = ruya_roms_take_list(ask, &list, &count);
    if (r < 0)
        return r;
    printf("%zu ROMs\n", count);
    for (size_t i = 0; i < count; i++) {
        say_rom(&list[i]);
        printf(" %s, %u members\n", list[i].title ? list[i].title : "(no title)", list[i].members);
    }
    ruya_roms_list_free(list, count);
    return 0;
}

static int say_opened(ruya_roms_ask *ask)
{
    ruya_rom *rom = NULL;
    void *data = NULL;
    size_t len = 0;
    int r = ruya_roms_take(ask, &rom);
    if (r == 0)
        r = ruya_roms_read(rom, 0, 1 << 20, &data, &len);
    if (r == 0) {
        say_rom(ruya_roms_info(rom));
        printf(" reads %zu bytes\n", len);
    }
    free(data);
    ruya_roms_close(rom);
    return r;
}

int main(int argc, char **argv)
{
    ruya_roms_ask *ask = NULL;
    const int hash = argc > 3 && strcmp(argv[1], "hash") == 0;
    const int may_ask = argc == 3 && strcmp(argv[1], "ask-list") == 0;
    int r;
    if (!hash && !may_ask && !(argc == 3 && strcmp(argv[1], "list") == 0)) {
        fprintf(stderr, "usage: library-calls hash <system> <sha1>... | list|ask-list <system>|all\n");
        return 2;
    }
    r = hash ? ruya_roms_hash(argv[2], (const char *const *)&argv[3], (size_t)argc - 3, &ask)
             : ruya_roms_list(strcmp(argv[2], "all") == 0 ? NULL : argv[2], may_ask, &ask);
    if (r == 0)
        r = ruya_roms_wait(ask, 30000);
    if (r == 0)
        printf("still waiting after 30 s\n");
    else if (r > 0)
        r = hash ? say_opened(ask) : say_list(ask);
    else
        printf("no answer: %s\n", strerror(-r));
    ruya_roms_ask_free(ask);
    return r != 0 || ferror(stdout);
}
