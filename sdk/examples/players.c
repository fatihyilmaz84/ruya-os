/* SPDX-License-Identifier: CC0-1.0 */
/* The example of the guide: docs/developers/players.md shows this file from the first #include on, and the docs lint
 * keeps the two equal. It prints who plays, for some seconds. `make test` builds it and runs it. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#include "ruya-players.h"

static ruya_players players; /* all zero at the start */

static struct {
    uint32_t person; /* whose score it is; 0: nobody's yet */
    int score;
} seats[RUYA_PLAYERS_MAX];

static struct result {
    int slot, score;
} *results; /* of everybody who does not play any more */
static int result_count;

static void put_aside(int slot, int score)
{
    struct result *more = realloc(results, (size_t)(result_count + 1) * sizeof *more);
    if (!more)
        return;
    results = more;
    results[result_count++] = (struct result){slot, score};
}

static void look_who_changed(void)
{
    printf("example:");
    for (int i = 0; i < players.count; i++) {
        const ruya_player *p = &players.player[i];
        if (seats[p->slot - 1].person != p->person) { /* another person may sit here now: they start at zero */
            if (seats[p->slot - 1].score)
                put_aside(p->slot, seats[p->slot - 1].score);
            seats[p->slot - 1].person = p->person;
            seats[p->slot - 1].score = 0;
        }
        printf(" Player %d #%06x%s", p->slot, (unsigned)p->color, p->away ? " (no controller)" : "");
    }
    putchar('\n');
}

int main(int argc, char **argv)
{
    const struct timespec frame = {.tv_nsec = 16000000};
    const int seconds = argc > 1 ? atoi(argv[1]) : 60;

    for (int i = 0; i < seconds * 60; i++) { /* your game's frames */
        if (ruya_players_update(&players) > 0)
            look_who_changed();
        for (int j = 0; j < players.count; j++)
            seats[players.player[j].slot - 1].score++; /* play, and draw each player in their colour */
        nanosleep(&frame, NULL);
    }
    for (int slot = 1; slot <= RUYA_PLAYERS_MAX; slot++) /* who plays now, and who left with nobody after them */
        if (seats[slot - 1].score)
            put_aside(slot, seats[slot - 1].score);
    for (int i = 0; i < result_count; i++)
        printf("example: result of a Player %d: %d\n", results[i].slot, results[i].score);
    free(results);
    return 0;
}
