/* SPDX-License-Identifier: CC0-1.0 */
/* The example of the guide: docs/developers/fullscreen-and-lifecycle.md shows this file from the first #include on, and
 * the docs lint keeps the two equal. It counts frames, and saves the count only when it is stopped. `make test` builds it,
 * runs it and stops it. */
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#include "ruya-lifecycle.h"
#include "ruya-saves.h"

static ruya_saves *saves;
static int may_save;
static int played; /* the game: frames */

static void load_game(void)
{
    void *data = NULL;
    size_t len = 0;
    int r = ruya_saves_open(NULL, NULL, &saves);
    if (r >= 0)
        r = ruya_saves_read(saves, RUYA_SAVE, "slot1", &data, &len);
    if (r >= 0 && len == sizeof played)
        played = *(int *)data;
    free(data);
    may_save = r >= 0 || r == -ENOENT; /* after another error there may be a save that you did not load: ask the player */
    printf("example: %d frames played before\n", played);
}

static void save_game(void) /* it returns when the save is on the disk */
{
    const ruya_save_info info = {.slot = "slot1", .title = "A quiet place", .autosave = 1};
    if (saves && may_save && ruya_saves_write(saves, &info, &played, sizeof played) >= 0)
        printf("example: saved %d frames\n", played);
    else
        printf("example: not saved\n");
}

int main(void)
{
    const struct timespec frame = {.tv_nsec = 16000000};
    ruya_lifecycle life = {0};
    uint32_t seen = 0;
    int quit = 0;

    setvbuf(stdout, NULL, _IOLBF, 0);
    /* Two ways to hear of a stop, and both end at `life.stopping`. The console says it first, to a game that has the
     * permission. The SIGTERM comes after it, and alone on a PC, or without the permission. A game that did not look
     * for 5 seconds must live through it to save at all. Call it before SDL_Init, which takes the signal too. */
    if (ruya_lifecycle_catch_sigterm() < 0)
        printf("example: a SIGTERM will not be told\n");
    load_game();
    while (!quit) { /* your game's frames */
        if (ruya_lifecycle_update(&life) > 0) {
            if (life.stopping) {
                printf("example: %d ms to save\n", life.ms_left);
                save_game(); /* it writes nothing if the save could not be loaded */
                ruya_lifecycle_saved(); /* after the last write: the console stops waiting */
                quit = 1;
            } else if (life.resumes != seen) {
                seen = life.resumes;
                printf("example: back after %d ms: open the pause menu\n", (int)life.paused_ms);
            }
        }
        played++; /* play, and draw */
        nanosleep(&frame, NULL);
    }
    ruya_saves_close(saves);
    return 0;
}
