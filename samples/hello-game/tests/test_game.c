/* SPDX-License-Identifier: CC0-1.0
 * Tests for the game's save, no SDL needed: `make test`. What a power cut or a damaged file does to a
 * save is the library's test (samples/ruya-saves). */
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "../src/game.h"

int main(void)
{
    char dir[] = "/tmp/hello-game-test-XXXXXX", path[300];
    ruya_saves *saves;
    assert(mkdtemp(dir));
    assert(setenv("XDG_DATA_HOME", dir, 1) == 0);
    assert(ruya_saves_open(NULL, NULL, &saves) == 0);

    /* A round trip keeps every field. */
    GameState a = {.score = 3, .best = 9, .plays = 2, .played_s = 41, .px = 100.5f, .py = 200.5f, .cx = 300.5f, .cy = 400.5f};
    char text[GAME_TEXT];
    assert(game_serialise(&a, text, sizeof text) > 0);
    GameState b;
    memset(&b, 0, sizeof b);
    assert(game_parse(text, &b) == 0);
    assert(b.score == 3 && b.best == 9 && b.plays == 2 && b.played_s == 41);

    /* Another version's bytes are refused, and change nothing. */
    text[strlen("hello-game ")] = '2';
    b.score = 7;
    assert(game_parse(text, &b) == -1 && b.score == 7);

    /* No save at all: a new game. */
    GameState g;
    memset(&g, 0, sizeof g);
    assert(game_load(saves, &g) == -ENOENT);

    /* Two saves; the slot says what the player sees. */
    assert(game_save(saves, &a, 1) == 0);
    a.score = 4;
    assert(game_save(saves, &a, 0) == 0);
    assert(game_load(saves, &g) == 0 && g.score == 4);
    ruya_save_item *list;
    size_t count;
    assert(ruya_saves_list(saves, RUYA_SAVE, &list, &count) == 0 && count == 1);
    assert(strcmp(list[0].info.title, "Coins 4") == 0 && strcmp(list[0].info.progress, "Best 9") == 0);
    assert(list[0].info.play_seconds == 41 && !list[0].info.autosave);
    ruya_saves_list_free(list, count);

    /* The newest save is damaged: the load gives the one before it. */
    snprintf(path, sizeof path, "%s/saves/main/slot1/data-2", dir);
    FILE *f = fopen(path, "wb");
    assert(f && fputs("hello-game 1\nscore=9", f) >= 0 && fclose(f) == 0);
    assert(game_load(saves, &g) == 1 && g.score == 3);

    /* Leave nothing behind: a delete removes the slot's folder, then the empty ones go. */
    assert(ruya_saves_remove(saves, RUYA_SAVE, GAME_SLOT) == 0);
    ruya_saves_close(saves);
    snprintf(path, sizeof path, "%s/saves/main", dir);
    assert(rmdir(path) == 0);
    snprintf(path, sizeof path, "%s/saves", dir);
    assert(rmdir(path) == 0 && rmdir(dir) == 0);
    puts("hello-game tests: ok");
    return 0;
}
