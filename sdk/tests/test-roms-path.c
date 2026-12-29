/* SPDX-License-Identifier: CC0-1.0 */
/* A ROM from a path: the part of ruya-roms that works on every system, so this test runs on Linux and Windows
 * alike. It writes its files into the current folder. */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#ifdef _WIN32
#include <direct.h>
#define mkdir(path, mode) _mkdir(path)
#define rmdir _rmdir
#else
#include <fcntl.h>
#include <unistd.h>
#endif

#include "ruya-roms.h"

static int failed;
#define CHECK(condition)                                                                                               \
    do {                                                                                                               \
        if (!(condition)) {                                                                                            \
            failed++;                                                                                                  \
            fprintf(stderr, "test-roms-path: line %d: %s\n", __LINE__, #condition);                                    \
        }                                                                                                              \
    } while (0)

#define DIR "roms-path.tmp"
#define BYTES "FILE \"a.bin\"\r\n\x1a after"

static void put(const char *path, const char *bytes, size_t len)
{
    FILE *f = fopen(path, "wb");
    if (!f || fwrite(bytes, 1, len, f) != len || fclose(f) != 0) {
        perror(path);
        exit(1);
    }
}

static int error_of(const char *path)
{
    ruya_roms_ask *ask = NULL;
    ruya_rom *rom = (ruya_rom *)&failed;
    int r, end;
    CHECK(ruya_roms_from_path(path, &ask) == 0);
    r = ruya_roms_poll(ask);
    end = ruya_roms_take(ask, &rom);
    CHECK(end == (r > 0 ? 0 : r) && (rom != NULL) == (r > 0));
    ruya_roms_close(rom);
    ruya_roms_ask_free(ask);
    return r;
}

static void a_file(const char *path, const char *name, const char *bytes, size_t want)
{
    ruya_roms_ask *ask = NULL;
    ruya_rom *rom = NULL, *twice = NULL;
    const ruya_rom_info *info;
    const char *at = NULL;
    void *data = NULL;
    size_t len = 0;
    CHECK(ruya_roms_from_path(path, &ask) == 0);
    CHECK(ruya_roms_wait(ask, -1) == 1);
    CHECK(ruya_roms_take(ask, &rom) == 0 && rom);
    CHECK(ruya_roms_take(ask, &twice) == -EINVAL && !twice);
    ruya_roms_ask_free(ask);
    if (!rom)
        return;
    info = ruya_roms_info(rom);
    CHECK(!info->id && !info->sha1 && !info->title && !info->system && !info->region && info->members == 1 && info->available == 1);
    CHECK(ruya_roms_path(rom, &at) == 0 && strcmp(at, path) == 0);
    CHECK(strcmp(ruya_roms_member_name(rom, 0), name) == 0 && !ruya_roms_member_name(rom, 1));
    CHECK(ruya_roms_read(rom, 0, want, &data, &len) == 0 && data && len == want && memcmp(data, bytes, want) == 0);
    free(data);
    CHECK(ruya_roms_read(rom, 1, want, &data, &len) == -EINVAL && !data);
    if (want > 0)
        CHECK(ruya_roms_read(rom, 0, want - 1, &data, &len) == -EFBIG && !data && len == 0);
#ifdef _WIN32
    CHECK(ruya_roms_fd(rom, 0) == -ENOSYS);
#else
    CHECK(ruya_roms_fd(rom, 0) >= 0 && ruya_roms_fd(rom, 1) == -EINVAL);
#endif
    ruya_roms_close(rom);
    CHECK(error_of(path) == 1); /* the close took nothing away */
}

int main(void)
{
    ruya_roms_ask *ask = (ruya_roms_ask *)&failed;
    mkdir(DIR, 0700);
    put(DIR "/Game \xc3\xa9.cue", "x", 1); /* so named by the C library: only the next check on Windows is UTF-8 */
    put(DIR "/game.cue", BYTES, sizeof BYTES - 1);
    put(DIR "/empty", "", 0);
    a_file(DIR "/game.cue", "game.cue", BYTES, sizeof BYTES - 1);
    a_file(DIR "/empty", "empty", "", 0);
    CHECK(error_of(DIR "/none") == -ENOENT);
    CHECK(error_of(DIR) == -EISDIR);
    CHECK(ruya_roms_from_path("", &ask) == -EINVAL && !ask);
    CHECK(ruya_roms_from_path(NULL, &ask) == -EINVAL);
#ifdef _WIN32
    /* No console: the same program, and every other ask is over at once. */
    CHECK(error_of("\xff") == -EINVAL);
    CHECK(ruya_roms_started_or_pick("snes", &ask) == 0 && ruya_roms_wait(ask, -1) == -ENOSYS);
    ruya_roms_ask_free(ask);
    CHECK(ruya_roms_pick("SNES", &ask) == -EINVAL && !ask);
#else
    a_file(DIR "/Game \xc3\xa9.cue", "Game \xc3\xa9.cue", "x", 1);
    {
        char at[64];
        int fd = open(DIR "/game.cue", O_RDONLY);
        snprintf(at, sizeof at, "/proc/self/fd/%d", fd); /* a port's ${rom} */
        a_file(at, strrchr(at, '/') + 1, BYTES, sizeof BYTES - 1);
        close(fd);
        mkfifo(DIR "/pipe", 0600);
        CHECK(error_of(DIR "/pipe") == -EINVAL); /* and it did not wait for the other end */
        remove(DIR "/pipe");
    }
#endif
    remove(DIR "/Game \xc3\xa9.cue");
    remove(DIR "/game.cue");
    remove(DIR "/empty");
    rmdir(DIR);
    if (!failed)
        puts("test-roms-path: ok");
    return failed != 0;
}
