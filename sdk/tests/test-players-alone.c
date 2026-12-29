/* SPDX-License-Identifier: CC0-1.0 */
/* The players without a console: one "Player 1". The same test on Linux and on Windows. */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "ruya-players.h"

static int failed;
#define CHECK(condition)                                                                                               \
    do {                                                                                                               \
        if (!(condition)) {                                                                                            \
            failed++;                                                                                                  \
            fprintf(stderr, "test-players-alone: line %d: %s\n", __LINE__, #condition);                                \
        }                                                                                                              \
    } while (0)

static void one_player(const ruya_players *players)
{
    const ruya_player *p = &players->player[0];
    CHECK(players->count == 1 && players->revision != 0);
    CHECK(p->slot == 1 && p->person == 1 && !p->away && p->color != 0 && strcmp(p->name, "Player 1") == 0);
    CHECK(!p->shared && !p->id[0] && !p->avatar[0]);
}

int main(void)
{
    static ruya_players players, late;
    const time_t begin = time(NULL);
#ifndef _WIN32
    setenv("DBUS_SYSTEM_BUS_ADDRESS", "unix:path=/nonexistent", 1);
#endif
    CHECK(ruya_players_update(NULL) == -EINVAL);
    CHECK(ruya_players_update(&players) == 1);
    one_player(&players);
    while (players.source == RUYA_PLAYERS_NOT_YET && time(NULL) - begin < 10)
        ruya_players_update(&players);
    CHECK(players.source == RUYA_PLAYERS_NO_CONSOLE);
    one_player(&players);
    CHECK(ruya_players_update(&players) == 0);
    CHECK(ruya_players_update(&late) == 1 && memcmp(&players, &late, sizeof late) == 0);
    if (!failed)
        puts("test-players-alone: ok");
    return failed != 0;
}
