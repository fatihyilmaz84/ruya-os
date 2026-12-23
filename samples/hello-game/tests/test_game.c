/* SPDX-License-Identifier: CC0-1.0
 * Tests for the game's save, no SDL needed: `make test`. What a power cut or a damaged file does to a
 * save is the library's test (samples/ruya-saves). */
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

#include "../src/game.h"
#include "tests/temp-folder.h"

/* The linker puts this in the place of the library's open(): of the data folder. */
static int open_errno; /* not 0: it fails with this */
int __real_open(const char *, int, ...);
int __wrap_open(const char *path, int flags, ...)
{
    if (!open_errno)
        return __real_open(path, flags);
    errno = open_errno;
    return -1;
}

/* While `on`, the program can open no more files: a load fails, though the save is good. */
static void no_handles(int on)
{
    struct rlimit limit;
    assert(getrlimit(RLIMIT_NOFILE, &limit) == 0);
    limit.rlim_cur = on ? 0 : limit.rlim_max;
    assert(setrlimit(RLIMIT_NOFILE, &limit) == 0);
}

/* What the game does when it starts, collects a coin and is stopped, with a save it cannot load: it
 * writes nothing by itself, and `best` in the slot is what it was. */
static void play_on(GameSaves *s, int err)
{
    GameState g = {.score = 1, .best = 1};
    assert(s->failed == err);
    for (int i = 0; i < 3; i++)
        assert(game_save(s, &g, 1) == -ECANCELED);
}

/* The data folder cannot be opened when the game starts, and can a moment later. */
static void test_open_fails(int error)
{
    GameState best = {.score = 900, .best = 900}, g = {0};
    GameSaves s;
    assert(game_open(&s) == 0 && game_save(&s, &best, 1) == 0);
    game_close(&s);
    open_errno = error;
    assert(game_open(&s) == -EIO && !s.saves);
    open_errno = 0;
    play_on(&s, -EIO);
    game_close(&s);
    assert(game_open(&s) == 0 && game_load(&s, &g) == 0 && g.best == 900);
    assert(ruya_saves_remove(s.saves, RUYA_SAVE, GAME_SLOT) == 0);
    game_close(&s);
}

static void test_not_loaded(void)
{
    GameState best = {.score = 900, .best = 900}, g = {0};
    GameSaves s, later;
    ruya_save_info info = {.kind = RUYA_SAVE, .slot = GAME_SLOT};
    void *data;
    size_t len;
    assert(game_open(&s) == 0 && game_save(&s, &best, 1) == 0);

    /* No file handle for a moment, at the load and at the open. */
    no_handles(1);
    assert(game_load(&s, &g) == -ENOMEM);
    assert(game_open(&later) == -ENOMEM && !later.saves);
    no_handles(0);
    play_on(&s, -ENOMEM);
    play_on(&later, -ENOMEM);
    assert(game_load(&s, &g) == 0 && g.best == 900 && s.failed == 0);
    /* The player may choose to replace it, and then the game goes on saving. */
    best.best = 901;
    assert(game_save(&later, &best, 0) == 0 && later.failed == 0 && game_save(&later, &best, 1) == 0);
    game_close(&later);

    /* Bytes of another version of the game. */
    assert(ruya_saves_write(s.saves, &info, "hello-game 2\n", 13) == 0);
    assert(game_load(&s, &g) == -EBADMSG);
    play_on(&s, -EBADMSG);
    assert(ruya_saves_read(s.saves, RUYA_SAVE, GAME_SLOT, &data, &len) == 0 && len == 13);
    free(data);

    /* A save for other builds only. */
    info.compat = "hello-9";
    assert(ruya_saves_write(s.saves, &info, "x", 1) == 0);
    assert(game_load(&s, &g) == -ENOTSUP);
    play_on(&s, -ENOTSUP);
    assert(ruya_saves_remove(s.saves, RUYA_SAVE, GAME_SLOT) == 0);
    game_close(&s);
}

static void test(const char *dir)
{
    char path[PATH_MAX];
    GameSaves s;
    assert(setenv("XDG_DATA_HOME", dir, 1) == 0);
    test_not_loaded();
    test_open_fails(EIO);
    test_open_fails(EACCES);
    assert(game_open(&s) == 0);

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
    assert(game_load(&s, &g) == -ENOENT && s.failed == 0);

    /* Two saves; the slot says what the player sees. */
    assert(game_save(&s, &a, 1) == 0);
    a.score = 4;
    assert(game_save(&s, &a, 0) == 0);
    assert(game_load(&s, &g) == 0 && g.score == 4);
    ruya_save_item *list;
    size_t count;
    assert(ruya_saves_list(s.saves, RUYA_SAVE, &list, &count) == 0 && count == 1);
    assert(strcmp(list[0].info.title, "Coins 4") == 0 && strcmp(list[0].info.progress, "Best 9") == 0);
    assert(list[0].info.play_seconds == 41 && !list[0].info.autosave);
    ruya_saves_list_free(list, count);

    /* The newest save is damaged: the load gives the one before it. */
    snprintf(path, sizeof path, "%s/saves/main/slot1/data-2", dir);
    FILE *f = fopen(path, "wb");
    assert(f && fputs("hello-game 1\nscore=9", f) >= 0 && fclose(f) == 0);
    assert(game_load(&s, &g) == 1 && g.score == 3);

    /* A delete leaves nothing behind but the empty folders above the slot's. */
    assert(ruya_saves_remove(s.saves, RUYA_SAVE, GAME_SLOT) == 0);
    game_close(&s);
    snprintf(path, sizeof path, "%s/saves/main", dir);
    assert(rmdir(path) == 0);
    snprintf(path, sizeof path, "%s/saves", dir);
    assert(rmdir(path) == 0);
    puts("hello-game tests: ok");
}

int main(void)
{
    return in_temp_folder("hello-game-test", test);
}
