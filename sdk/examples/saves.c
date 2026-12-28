/* SPDX-License-Identifier: CC0-1.0 */
/* The example the guide opens with (docs/developers/saves-and-data.md shows these lines): load, save,
 * done. `make test` builds it and runs it. */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>

#include "ruya-saves.h"

static int load_and_save(const void *bytes, size_t size)
{
    ruya_saves *saves = NULL;
    void *data = NULL;
    size_t len = 0;

    int err = ruya_saves_open(NULL, NULL, &saves); /* one game, no options */
    if (err < 0)
        return err;
    int loaded = ruya_saves_read(saves, RUYA_SAVE, "slot1", &data, &len); /* read before you write */
    if (loaded >= 0)
        free(data); /* after loading it */

    /* Later, when the player saves. After any other error there may be a save you did not load:
     * ask the player before you write over it. */
    if (loaded >= 0 || loaded == -ENOENT) {
        ruya_save_info info = {.kind = RUYA_SAVE, .slot = "slot1", .title = "Harbour gate",
                               .progress = "Chapter 3", .play_seconds = 4210};
        err = ruya_saves_write(saves, &info, bytes, size); /* whole or not at all; < 0: tell the player */
    } else {
        err = loaded;
    }
    ruya_saves_close(saves);
    return err;
}

int main(void)
{
    int err = load_and_save("your own bytes", 14);
    printf("example: %s\n", err < 0 ? "not saved" : "saved");
    return err < 0;
}
