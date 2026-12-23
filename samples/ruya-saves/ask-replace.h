/* SPDX-License-Identifier: CC0-1.0 */
/*
 * The question the samples ask when the save there is could not be loaded: keep it, or start again and
 * replace it. A sample screen on SDL 3, not part of the library: a game you ship draws its own.
 */
#ifndef RUYA_ASK_REPLACE_H
#define RUYA_ASK_REPLACE_H

#include <SDL3/SDL.h>

#include "ruya-saves.h"

/* A press in the first moments is no answer: it may be one of before the question, or of a button that
 * is held: a controller that has just been opened may report that as a press. */
#define ASK_DEAF_MS 300

enum ask_answer { ASK_NONE, ASK_REPLACE, ASK_KEEP };

struct ask {
    const char *what;    /* "Your save" */
    const char *why;     /* a sentence of its own */
    bool can_replace;    /* false: a newer version of the format, which no write replaces */
    bool on_replace;     /* the focused row; it starts on "keep", so a press by reflex loses nothing */
    SDL_JoystickID held; /* the controller whose stick moved the focus and is not back yet, or 0 */
    bool look;           /* a controller appeared, and nobody looked yet whether its stick is held */
    Uint64 deaf_until;   /* nanoseconds, as an event's timestamp */
};

/* The question is on the screen from now on. `err` is the negative errno of the failed load of this
 * slot; `saves` may be NULL when it was the open that failed. */
void ask_start(struct ask *q, const char *what, int err, ruya_saves *saves, ruya_save_kind kind, const char *slot);

/* What an event answers. The D-pad, the left stick and the arrows move the focus, A or Enter picks the
 * focused row, B or Esc keeps the save, and nothing else is an answer. */
enum ask_answer ask_event(struct ask *q, const SDL_Event *e);

/* Draws it, in every frame, for a logical size of 1920 x 1080. `pad`: name the controller's buttons, not the keys. */
void ask_draw(SDL_Renderer *renderer, struct ask *q, bool pad);

#endif
