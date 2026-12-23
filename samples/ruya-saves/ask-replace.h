/* SPDX-License-Identifier: CC0-1.0 */
/*
 * The question a game asks when the save there is could not be loaded: start again and replace it, or
 * keep it. For a game on SDL 3; copy it beside ruya-saves.c when you like, or draw your own.
 */
#ifndef RUYA_ASK_REPLACE_H
#define RUYA_ASK_REPLACE_H

#include <SDL3/SDL.h>

/* A press in the first moments is no answer: it may be one of before the question, or of a button that
 * is held: a controller that has just been opened may report that as a press. */
#define ASK_DEAF_MS 300

enum ask_answer { ASK_NONE, ASK_REPLACE, ASK_KEEP };

struct ask {
    const char *what; /* "Your save" */
    const char *why;  /* a sentence of its own */
    Uint64 deaf_until; /* nanoseconds, as an event's timestamp */
};

/* The question is on the screen from now on. `err` is the negative errno of the failed load. */
void ask_start(struct ask *q, const char *what, int err);

/* What an event answers: A or Enter replaces, B or Esc keeps, and nothing else is an answer. */
enum ask_answer ask_event(struct ask *q, const SDL_Event *e);

/* Draws it, for a logical size of 1920 x 1080. `pad`: name the controller's buttons, not the keys. */
void ask_draw(SDL_Renderer *renderer, const struct ask *q, bool pad);

#endif
