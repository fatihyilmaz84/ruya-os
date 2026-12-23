/* SPDX-License-Identifier: CC0-1.0 */
#ifndef HELLO_GAME_H
#define HELLO_GAME_H

#include <stddef.h>
#include <stdint.h>

#include "ruya-saves.h"

/* The world is 1920 x 1080; the window scales it to the real screen. */
#define WORLD_W 1920.0f
#define WORLD_H 1080.0f
/* 5 % of the screen is kept free at every edge (overscan, docs/specs/04 section 2). */
#define SAFE_X 96.0f
#define SAFE_Y 54.0f

typedef struct {
    int score;           /* coins collected in this game */
    int best;            /* best score ever */
    int plays;           /* how many times the game was started */
    unsigned played_s;   /* seconds played in total */
    float px, py;        /* the player */
    float cx, cy;        /* the coin */
} GameState;

/* A new game; `rnd` places the first coin. Keeps best/plays/played_s of `g` untouched. */
void game_new(GameState *g, uint32_t rnd);

/* Moves the player by (dx, dy) in -1..1 units per second. Returns 1 if a coin was collected. */
int game_step(GameState *g, float dx, float dy, float dt, uint32_t rnd);

/* The one slot of this game, and the most text its save has. */
#define GAME_SLOT "slot1"
#define GAME_TEXT 512

/* The save's own bytes: a version line, then one line per value. Returns their length. */
size_t game_serialise(const GameState *g, char *out, size_t cap);

/* Parses that text. Returns 0, or -1 if it is not this version's (`g` is unchanged). */
int game_parse(const char *text, GameState *g);

/* The game's saves, and what became of the load. */
typedef struct {
    ruya_saves *saves;
    int failed; /* 0, or why the save that is there could not be loaded: a negative errno */
} GameSaves;

/* Opens the saves. 0, or a negative errno of ruya_saves_open. */
int game_open(GameSaves *s);

/* Loads the slot: 0, 1 (the last save was damaged: this is the one before it) or a negative errno,
 * when `g` is unchanged. Only -ENOENT means that there is no save. After any other one the save may
 * still be good (a newer version made it, no memory was left), so `failed` is set and the game does
 * not save over it by itself. */
int game_load(GameSaves *s, GameState *g);

/* Saves the slot. `autosave`: the game does it by itself, not the player; -ECANCELED then while
 * `failed` is set. When the player does it, they chose to replace that save, and `failed` is cleared.
 * Any negative errno means it is not saved. */
int game_save(GameSaves *s, const GameState *g, int autosave);

void game_close(GameSaves *s);

#endif
