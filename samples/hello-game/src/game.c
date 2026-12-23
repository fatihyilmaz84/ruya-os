/* SPDX-License-Identifier: CC0-1.0 */
#include "game.h"

#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

#define SPEED 700.0f      /* pixels per second */
#define PLAYER_SIZE 48.0f
#define COIN_SIZE 32.0f

static void place_coin(GameState *g, uint32_t rnd)
{
    float span_x = WORLD_W - 2 * SAFE_X - COIN_SIZE;
    float span_y = WORLD_H - 2 * SAFE_Y - COIN_SIZE - 120.0f; /* room for the score line */
    g->cx = SAFE_X + (float)(rnd & 0xFFFF) / 65535.0f * span_x;
    g->cy = SAFE_Y + 120.0f + (float)((rnd >> 16) & 0xFFFF) / 65535.0f * span_y;
}

void game_new(GameState *g, uint32_t rnd)
{
    g->score = 0;
    g->px = WORLD_W / 2;
    g->py = WORLD_H / 2;
    place_coin(g, rnd);
}

int game_step(GameState *g, float dx, float dy, float dt, uint32_t rnd)
{
    g->px += dx * SPEED * dt;
    g->py += dy * SPEED * dt;
    if (g->px < SAFE_X) g->px = SAFE_X;
    if (g->px > WORLD_W - SAFE_X - PLAYER_SIZE) g->px = WORLD_W - SAFE_X - PLAYER_SIZE;
    if (g->py < SAFE_Y + 120.0f) g->py = SAFE_Y + 120.0f;
    if (g->py > WORLD_H - SAFE_Y - PLAYER_SIZE) g->py = WORLD_H - SAFE_Y - PLAYER_SIZE;

    float ox = (g->px + PLAYER_SIZE / 2) - (g->cx + COIN_SIZE / 2);
    float oy = (g->py + PLAYER_SIZE / 2) - (g->cy + COIN_SIZE / 2);
    if (fabsf(ox) < (PLAYER_SIZE + COIN_SIZE) / 2 && fabsf(oy) < (PLAYER_SIZE + COIN_SIZE) / 2) {
        g->score++;
        if (g->score > g->best)
            g->best = g->score;
        place_coin(g, rnd);
        return 1;
    }
    return 0;
}

/* One line per value. No checksum: ruya-saves keeps the SHA-256 of these bytes and checks it. */
size_t game_serialise(const GameState *g, char *out, size_t cap)
{
    int n = snprintf(out, cap,
                     "hello-game 1\n"
                     "score=%d\nbest=%d\nplays=%d\nplayed=%u\n"
                     "px=%.1f\npy=%.1f\ncx=%.1f\ncy=%.1f\n",
                     g->score, g->best, g->plays, g->played_s, g->px, g->py, g->cx, g->cy);
    return n < 0 || (size_t)n >= cap ? 0 : (size_t)n;
}

int game_parse(const char *text, GameState *g)
{
    GameState t = *g;
    int got = sscanf(text,
                     "hello-game 1\nscore=%d\nbest=%d\nplays=%d\nplayed=%u\n"
                     "px=%f\npy=%f\ncx=%f\ncy=%f\n",
                     &t.score, &t.best, &t.plays, &t.played_s, &t.px, &t.py, &t.cx, &t.cy);
    if (got != 8 || t.score < 0 || t.best < t.score)
        return -1;
    *g = t;
    return 0;
}

int game_open(GameSaves *s)
{
    int err = ruya_saves_open(NULL, NULL, &s->saves); /* one game, no options */
    s->failed = err == -ENOENT ? 0 : err;             /* no data folder: there is no save in it */
    return err;
}

static int load(ruya_saves *saves, GameState *g)
{
    char text[GAME_TEXT];
    void *data;
    size_t len;
    int err = ruya_saves_read(saves, RUYA_SAVE, GAME_SLOT, &data, &len);
    if (err < 0)
        return err;
    snprintf(text, sizeof text, "%.*s", (int)(len < sizeof text ? len : 0), (const char *)data);
    free(data);
    return game_parse(text, g) == 0 ? err : -EBADMSG;
}

int game_load(GameSaves *s, GameState *g)
{
    int err = load(s->saves, g);
    s->failed = err < 0 && err != -ENOENT ? err : 0;
    return err;
}

int game_save(GameSaves *s, const GameState *g, int autosave)
{
    char text[GAME_TEXT], title[40], progress[40];
    size_t len = game_serialise(g, text, sizeof text);
    ruya_save_info info = {.kind = RUYA_SAVE, .slot = GAME_SLOT, .title = title, .progress = progress,
                           .play_seconds = g->played_s, .autosave = autosave};
    int err = 0;
    if (len == 0)
        return -EINVAL;
    if (s->failed && autosave)
        return -ECANCELED;
    if (!s->saves) /* it could not be opened at the start */
        err = ruya_saves_open(NULL, NULL, &s->saves);
    if (err < 0)
        return err;
    snprintf(title, sizeof title, "Coins %d", g->score);
    snprintf(progress, sizeof progress, "Best %d", g->best);
    err = ruya_saves_write(s->saves, &info, text, len);
    if (err >= 0)
        s->failed = 0;
    return err;
}

void game_close(GameSaves *s)
{
    ruya_saves_close(s->saves);
    s->saves = NULL;
}
