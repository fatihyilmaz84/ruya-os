/* SPDX-License-Identifier: CC0-1.0
 * The whole game, without a screen, when its save cannot be loaded: `make test-window`. Needs SDL 3. */
#define main game_main
#include "../src/main.c"
#undef main

#include "tests/drive-question.h"

int main(void)
{
    static char *argv[] = {"hello-game", NULL};
    char home[] = "/tmp/hello-game-question-XXXXXX", path[4500];
    const struct sample sample = {.name = "hello-game", .main = game_main, .argv = argv, .kind = RUYA_SAVE,
                                  .slot = GAME_SLOT, .asks_again = 1};
    ruya_saves *s;
    if (!mkdtemp(home) || setenv("XDG_DATA_HOME", home, 1) != 0)
        return 1;
    drive_question(&sample, home);
    /* Leave nothing behind. */
    if (ruya_saves_open(NULL, NULL, &s) != 0 || ruya_saves_remove(s, RUYA_SAVE, GAME_SLOT) != 0)
        return 1;
    ruya_saves_close(s);
    snprintf(path, sizeof path, "%s/saves/main", home);
    rmdir(path);
    snprintf(path, sizeof path, "%s/saves", home);
    if (rmdir(path) != 0 || rmdir(home) != 0)
        return 1;
    puts("hello-game question: ok");
    return 0;
}
