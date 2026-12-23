/* SPDX-License-Identifier: CC0-1.0
 * The whole game, without a screen, when its save cannot be loaded: `make test-window`. Needs SDL 3. */
#define main game_main
#include "../src/main.c"
#undef main

#include "tests/drive-question.h"
#include "tests/temp-folder.h"

static void test(const char *folder)
{
    static char *argv[] = {"hello-game", NULL};
    const struct sample sample = {.name = "hello-game", .main = game_main, .argv = argv, .kind = RUYA_SAVE,
                                  .slot = GAME_SLOT, .asks_again = 1};
    drive_question(&sample, folder);
    puts("hello-game question: ok");
}

int main(void)
{
    return in_temp_folder("hello-game-question", test);
}
