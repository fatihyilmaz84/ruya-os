/* SPDX-License-Identifier: CC0-1.0 */
/* The whole player, without a screen and with its test ROM from a file, when the state of that ROM
 * cannot be loaded. */
#define main chip8_main
#include "../src/main.c"
#undef main

#include "tests/drive-question.h"
#include "tests/temp-folder.h"

static void test(const char *folder)
{
    static char *argv[] = {"chip8", "--rom", "tests/test.ch8", NULL};
    static const char *const accepts[] = {COMPAT, NULL};
    const struct sample sample = {.name = "chip8", .main = chip8_main, .argv = argv, .kind = RUYA_STATE,
                                  .game = "crc-22dd2fcb", .slot = STATE_SLOT, .accepts = accepts};
    drive_question(&sample, folder);
    puts("chip8 question: ok");
}

int main(void)
{
    return in_temp_folder("chip8-question", test);
}
