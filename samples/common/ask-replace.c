/* SPDX-License-Identifier: CC0-1.0 */
#include <errno.h>

#include "ask-replace.h"

#define STICK_PUSHED 16384 /* half the travel; it counts again once it is back below the half of that */

/* Whether the slot is of a newer version of the format: the list then knows nothing of it but its name. */
static bool newer_format(ruya_saves *saves, ruya_save_kind kind, const char *slot)
{
    ruya_save_item *list;
    size_t count;
    bool newer = false;
    if (ruya_saves_list(saves, kind, &list, &count) != 0)
        return false; /* unknown; a write would refuse it and leave it whole */
    for (size_t i = 0; i < count; i++)
        if (SDL_strcmp(list[i].info.slot, slot) == 0)
            newer = !list[i].fits && !list[i].damaged && !list[i].info.compat;
    ruya_saves_list_free(list, count);
    return newer;
}

static const char *reason(const struct ask *q, int err)
{
    if (!q->can_replace)
        return "A newer version of this game made it.";
    if (err == -ENOTSUP)
        return "Another version of this game made it.";
    if (err == -EBADMSG)
        return "It is damaged, or another version made it.";
    return "Reading it failed. It may still be good.";
}

static bool pushed(int value)
{
    return value > STICK_PUSHED || value < -STICK_PUSHED;
}

/* The controller whose stick is pushed now, or 0. */
static SDL_JoystickID held_stick(void)
{
    SDL_JoystickID *pads = SDL_GetGamepads(NULL), held = 0;
    for (int i = 0; pads && pads[i] && !held; i++) {
        SDL_Gamepad *pad = SDL_GetGamepadFromID(pads[i]); /* NULL when it is not open */
        if (pad && pushed(SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFTY)))
            held = pads[i];
    }
    SDL_free(pads);
    return held;
}

/* A stick that is held since before the question is not for it. SDL reports it only when it moves again,
 * so this looks. */
static void look(struct ask *q)
{
    q->held = held_stick();
    q->look = false;
}

void ask_start(struct ask *q, const char *what, int err, ruya_saves *saves, ruya_save_kind kind, const char *slot)
{
    q->what = what;
    q->can_replace = err != -ENOTSUP || !newer_format(saves, kind, slot);
    q->why = reason(q, err);
    q->on_replace = false;
    look(q);
    q->deaf_until = SDL_GetTicksNS() + SDL_MS_TO_NS(ASK_DEAF_MS);
}

/* One push of a stick is one step: -1 up, 1 down, else 0. */
static int stick_step(struct ask *q, const SDL_GamepadAxisEvent *e)
{
    if (e->axis != SDL_GAMEPAD_AXIS_LEFTY)
        return 0;
    if (q->held) {
        if (q->held == e->which && !pushed(e->value * 2))
            q->held = 0;
        return 0;
    }
    if (!pushed(e->value))
        return 0;
    q->held = e->which;
    return e->value < 0 ? -1 : 1;
}

enum ask_answer ask_event(struct ask *q, const SDL_Event *e)
{
    enum ask_answer picked = q->on_replace ? ASK_REPLACE : ASK_KEEP, answer = ASK_NONE;
    int step = 0;
    if (e->type == SDL_EVENT_GAMEPAD_ADDED) {
        q->deaf_until = SDL_GetTicksNS() + SDL_MS_TO_NS(ASK_DEAF_MS);
        q->look = true; /* in the next frame: the program opens it after this */
    }
    if (e->type == SDL_EVENT_GAMEPAD_REMOVED && e->gdevice.which == q->held)
        q->held = 0;
    if (e->type == SDL_EVENT_GAMEPAD_AXIS_MOTION && !q->look)
        step = stick_step(q, &e->gaxis);
    if (e->type == SDL_EVENT_GAMEPAD_BUTTON_DOWN) {
        switch (e->gbutton.button) {
        case SDL_GAMEPAD_BUTTON_DPAD_UP: step = -1; break;
        case SDL_GAMEPAD_BUTTON_DPAD_DOWN: step = 1; break;
        case SDL_GAMEPAD_BUTTON_SOUTH: answer = picked; break;
        case SDL_GAMEPAD_BUTTON_EAST: answer = ASK_KEEP; break;
        default: break;
        }
    }
    if (e->type == SDL_EVENT_KEY_DOWN && !e->key.repeat) {
        switch (e->key.key) {
        case SDLK_UP: step = -1; break;
        case SDLK_DOWN: step = 1; break;
        case SDLK_RETURN: answer = picked; break;
        case SDLK_ESCAPE: answer = ASK_KEEP; break;
        default: break;
        }
    }
    if (e->common.timestamp < q->deaf_until)
        return ASK_NONE;
    if (step)
        q->on_replace = q->can_replace && step > 0;
    return answer;
}

static void line(SDL_Renderer *renderer, float x, float y, const char *text)
{
    SDL_SetRenderScale(renderer, 4.0f, 4.0f); /* the built-in font is 8 px: 32 px */
    SDL_RenderDebugText(renderer, x / 4.0f, y / 4.0f, text);
    SDL_SetRenderScale(renderer, 1.0f, 1.0f);
}

/* The focused row is a light bar with dark text and a mark. */
static void row(SDL_Renderer *renderer, float y, const char *text, bool focused)
{
    const SDL_FRect bar = {168, y - 20, 1240, 72};
    char marked[80];
    SDL_snprintf(marked, sizeof marked, "%s %s", focused ? ">" : " ", text);
    SDL_SetRenderDrawColor(renderer, 240, 244, 255, 255);
    if (focused) {
        SDL_RenderFillRect(renderer, &bar);
        SDL_SetRenderDrawColor(renderer, 14, 18, 36, 255);
    }
    line(renderer, 192, y, marked);
    SDL_SetRenderDrawColor(renderer, 240, 244, 255, 255);
}

void ask_draw(SDL_Renderer *renderer, struct ask *q, bool pad)
{
    char first[80];
    if (q->look || SDL_GetTicksNS() < q->deaf_until)
        look(q);
    SDL_snprintf(first, sizeof first, "%s could not be loaded.", q->what);
    SDL_SetRenderDrawColor(renderer, 14, 18, 36, 255);
    SDL_RenderClear(renderer);
    SDL_SetRenderDrawColor(renderer, 240, 244, 255, 255);
    line(renderer, 192, 320, first);
    line(renderer, 192, 380, q->why);
    row(renderer, 500, "Keep it and play without saving", !q->on_replace);
    if (q->can_replace)
        row(renderer, 580, "Start again and replace it for good", q->on_replace);
    if (q->can_replace)
        line(renderer, 192, 720, pad ? "D-pad: move   A: choose   B: keep it" : "Arrows: move   Enter: choose   Esc: keep it");
    else
        line(renderer, 192, 720, pad ? "A: keep it" : "Enter: keep it");
}
