/* SPDX-License-Identifier: CC0-1.0 */
#include <errno.h>

#include "ask-replace.h"

static const char *reason(int err)
{
    if (err == -ENOTSUP)
        return "Another version of this game made it.";
    if (err == -EBADMSG)
        return "It is damaged, or another version made it.";
    return "Reading it failed. It may still be good.";
}

void ask_start(struct ask *q, const char *what, int err)
{
    q->what = what;
    q->why = reason(err);
    q->deaf_until = SDL_GetTicksNS() + SDL_MS_TO_NS(ASK_DEAF_MS);
}

enum ask_answer ask_event(struct ask *q, const SDL_Event *e)
{
    if (e->type == SDL_EVENT_GAMEPAD_ADDED)
        q->deaf_until = SDL_GetTicksNS() + SDL_MS_TO_NS(ASK_DEAF_MS);
    if (e->common.timestamp < q->deaf_until)
        return ASK_NONE;
    if (e->type == SDL_EVENT_GAMEPAD_BUTTON_DOWN)
        return e->gbutton.button == SDL_GAMEPAD_BUTTON_SOUTH  ? ASK_REPLACE
               : e->gbutton.button == SDL_GAMEPAD_BUTTON_EAST ? ASK_KEEP
                                                              : ASK_NONE;
    if (e->type == SDL_EVENT_KEY_DOWN && !e->key.repeat)
        return e->key.key == SDLK_RETURN ? ASK_REPLACE : e->key.key == SDLK_ESCAPE ? ASK_KEEP : ASK_NONE;
    return ASK_NONE;
}

static void line(SDL_Renderer *renderer, float x, float y, const char *text)
{
    SDL_RenderDebugText(renderer, x / 4.0f, y / 4.0f, text);
}

void ask_draw(SDL_Renderer *renderer, const struct ask *q, bool pad)
{
    char first[80];
    SDL_snprintf(first, sizeof first, "%s could not be loaded.", q->what);
    SDL_SetRenderDrawColor(renderer, 14, 18, 36, 255);
    SDL_RenderClear(renderer);
    SDL_SetRenderDrawColor(renderer, 240, 244, 255, 255);
    SDL_SetRenderScale(renderer, 4.0f, 4.0f); /* the built-in font is 8 px: 32 px */
    line(renderer, 192, 360, first);
    line(renderer, 192, 420, q->why);
    line(renderer, 192, 540, pad ? "A" : "Enter");
    line(renderer, 416, 540, "Start again and replace it for good");
    line(renderer, 192, 600, pad ? "B" : "Esc");
    line(renderer, 416, 600, "Keep it and play without saving");
    SDL_SetRenderScale(renderer, 1.0f, 1.0f);
}
