/* SPDX-License-Identifier: CC0-1.0 */
/* The lifecycle without a console: nothing happens, and only a SIGTERM that was asked for counts. The same test on
 * Linux and on Windows, which has no SIGTERM. */
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ruya-lifecycle.h"

static int failed;
#define CHECK(condition)                                                                                               \
    do {                                                                                                               \
        if (!(condition)) {                                                                                            \
            failed++;                                                                                                  \
            fprintf(stderr, "test-lifecycle-alone: line %d: %s\n", __LINE__, #condition);                              \
        }                                                                                                              \
    } while (0)

int main(void)
{
    static ruya_lifecycle life;
    static const ruya_lifecycle nothing;
#ifndef _WIN32
    setenv("DBUS_SYSTEM_BUS_ADDRESS", "unix:path=/nonexistent", 1);
#endif
    CHECK(ruya_lifecycle_update(NULL) == -EINVAL);
    CHECK(ruya_lifecycle_catch_sigterm() == 0);
    CHECK(ruya_lifecycle_catch_sigterm() == 0);
    for (int i = 0; i < 1000; i++)
        CHECK(ruya_lifecycle_update(&life) == 0);
    CHECK(memcmp(&life, &nothing, sizeof life) == 0);
    CHECK(ruya_lifecycle_saved() == 0);
#ifndef _WIN32
    raise(SIGTERM);
    CHECK(ruya_lifecycle_update(&life) == 1 && life.stopping == 1 && life.ms_left > 4000 && life.ms_left <= 5000);
    CHECK(ruya_lifecycle_update(&life) == 0 && life.stopping == 1);
    CHECK(ruya_lifecycle_saved() == 0);
#else
    ruya_lifecycle_sigterm();
    CHECK(ruya_lifecycle_update(&life) == 0 && !life.stopping);
#endif
    if (!failed)
        puts("test-lifecycle-alone: ok");
    return failed != 0;
}
