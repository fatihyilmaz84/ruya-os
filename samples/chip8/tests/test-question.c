/* SPDX-License-Identifier: CC0-1.0 */
/* The whole player, without a screen and with its test ROM from a file, when the state of that ROM
 * cannot be loaded. */
#define main chip8_main
#include "../src/main.c"
#undef main

#include "tests/drive-question.h"

int main(void)
{
    static char *argv[] = {"chip8", "--rom", "tests/test.ch8", NULL};
    static const char *const accepts[] = {COMPAT, NULL};
    char home[] = "/tmp/chip8-question-XXXXXX", path[4500];
    const struct sample sample = {.name = "chip8", .main = chip8_main, .argv = argv, .kind = RUYA_STATE,
                                  .game = "crc-22dd2fcb", .slot = STATE_SLOT, .accepts = accepts};
    ruya_saves *s;
    if (!mkdtemp(home) || setenv("XDG_DATA_HOME", home, 1) != 0)
        return 1;
    drive_question(&sample, home);
    /* Leave nothing behind. */
    if (ruya_saves_open(sample.game, NULL, &s) != 0 || ruya_saves_remove(s, RUYA_STATE, STATE_SLOT) != 0)
        return 1;
    ruya_saves_close(s);
    snprintf(path, sizeof path, "%s/states/%s", home, sample.game);
    rmdir(path);
    snprintf(path, sizeof path, "%s/states", home);
    if (rmdir(path) != 0 || rmdir(home) != 0)
        return 1;
    puts("chip8 question: ok");
    return 0;
}
