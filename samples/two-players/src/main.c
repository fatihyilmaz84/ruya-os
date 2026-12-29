/* SPDX-License-Identifier: CC0-1.0
 *
 * Two Players: who plays with which controller, in a game for one to four people.
 *  - a controller that appears is a player who joins, one that goes is a player who leaves: no "press A to join";
 *  - on RuyaOS player 2 is player 2 in the game too, whichever controller came first (ruya_input_seat); on a PC,
 *    where nobody knows, a controller takes the first free place;
 *  - a player whose controller went keeps the place, and goes on when it is back;
 *  - SDL names the button (A or Cross) and rumbles.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <SDL3/SDL.h>

#include "ruya-input.h"

#define PLAYERS 4
/* The world is 640x360 and SDL scales it to the screen: its 8 px font is 24 px at 1080p, the smallest text the guide
 * allows. Nothing that matters is outside the safe area. */
#define WORLD_W 640.0f
#define WORLD_H 360.0f
#define SAFE_X 32.0f
#define SAFE_Y 18.0f
#define SIZE 24.0f
#define SPEED 160.0f /* a second */

struct player {
    int joined;       /* once; the place stays theirs */
    SDL_Gamepad *pad; /* NULL: no controller now */
    float x, y;
};

static struct player players[PLAYERS];

static struct player *player_with(SDL_JoystickID id)
{
    for (int i = 0; i < PLAYERS; i++)
        if (players[i].pad && SDL_GetGamepadID(players[i].pad) == id)
            return &players[i];
    return NULL;
}

/* The place for a controller: its seat, or the first one that no controller has. */
static struct player *place_for(int seat)
{
    if (seat >= 1 && seat <= PLAYERS && !players[seat - 1].pad)
        return &players[seat - 1];
    for (int i = 0; i < PLAYERS; i++)
        if (!players[i].pad)
            return &players[i];
    return NULL;
}

/* Gives a controller to a player, when there is a place. */
static void controller_added(SDL_JoystickID id)
{
    if (player_with(id))
        return; /* it got a place before its event came: controller_removed */
    SDL_Gamepad *pad = SDL_OpenGamepad(id);
    if (!pad)
        return; /* gone already */
    const char *path = SDL_GetGamepadPath(pad); /* NULL when SDL has none */
    int seat = ruya_input_seat(path);           /* once, here: the answer stays true until it is removed */
    struct player *p = place_for(seat);
    SDL_UpdateGamepads(); /* or SDL does not know yet that it went meanwhile */
    if (!p || !SDL_GamepadConnected(pad)) {
        SDL_CloseGamepad(pad); /* a fifth one, which waits for a place, or one that is gone again */
        return;
    }
    p->pad = pad;
    printf("two-players: player %d %s: %s, seat %d, %s\n", (int)(p - players) + 1, p->joined ? "is back" : "joined",
           SDL_GetGamepadName(pad), seat, path ? path : "no path");
    if (!p->joined) {
        p->joined = 1;
        p->x = WORLD_W * (float)(p - players + 1) / (PLAYERS + 1) - SIZE / 2;
        p->y = WORLD_H / 2;
    }
}

static void controller_removed(SDL_JoystickID id)
{
    struct player *p = player_with(id);
    if (!p)
        return;
    SDL_CloseGamepad(p->pad);
    p->pad = NULL;
    printf("two-players: player %d has no controller\n", (int)(p - players) + 1);
    /* A fifth controller that waited can have the place. */
    SDL_JoystickID *ids = SDL_GetGamepads(NULL);
    for (int i = 0; ids && ids[i]; i++)
        controller_added(ids[i]);
    SDL_free(ids);
}

/* The bottom button as this controller names it. */
static const char *south_of(SDL_Gamepad *pad)
{
    switch (SDL_GetGamepadButtonLabel(pad, SDL_GAMEPAD_BUTTON_SOUTH)) {
    case SDL_GAMEPAD_BUTTON_LABEL_A: return "A";
    case SDL_GAMEPAD_BUTTON_LABEL_B: return "B"; /* Nintendo */
    case SDL_GAMEPAD_BUTTON_LABEL_CROSS: return "Cross";
    default: return "Bottom button";
    }
}

static void button_down(const SDL_GamepadButtonEvent *e)
{
    struct player *p = player_with(e->which);
    if (!p || e->button != SDL_GAMEPAD_BUTTON_SOUTH)
        return;
    SDL_RumbleGamepad(p->pad, 0x6000, 0x6000, 250); /* false when it has no motors, which is fine */
    printf("two-players: player %d pressed %s\n", (int)(p - players) + 1, south_of(p->pad));
}

/* -1 to 1 along one axis: the stick with a dead zone, or the D-pad. */
static float axis(SDL_Gamepad *pad, SDL_GamepadAxis stick, SDL_GamepadButton less, SDL_GamepadButton more)
{
    float v = SDL_GetGamepadAxis(pad, stick) / 32767.0f;
    if (v > -0.2f && v < 0.2f)
        v = 0;
    v += (float)SDL_GetGamepadButton(pad, more) - (float)SDL_GetGamepadButton(pad, less);
    return SDL_clamp(v, -1.0f, 1.0f);
}

static void move(struct player *p, float seconds)
{
    p->x += SPEED * seconds * axis(p->pad, SDL_GAMEPAD_AXIS_LEFTX, SDL_GAMEPAD_BUTTON_DPAD_LEFT, SDL_GAMEPAD_BUTTON_DPAD_RIGHT);
    p->y += SPEED * seconds * axis(p->pad, SDL_GAMEPAD_AXIS_LEFTY, SDL_GAMEPAD_BUTTON_DPAD_UP, SDL_GAMEPAD_BUTTON_DPAD_DOWN);
    p->x = SDL_clamp(p->x, SAFE_X, WORLD_W - SAFE_X - SIZE);
    p->y = SDL_clamp(p->y, SAFE_Y + 48, WORLD_H - SAFE_Y - SIZE); /* below the text */
}

static void draw(SDL_Renderer *r)
{
    static const SDL_Color colours[PLAYERS] = {{90, 190, 255, 255}, {255, 130, 110, 255}, {130, 220, 120, 255}, {255, 205, 60, 255}};
    int anyone = 0;
    SDL_SetRenderDrawColor(r, 14, 18, 36, 255);
    SDL_RenderClear(r);
    for (int i = 0; i < PLAYERS; i++) {
        const struct player *p = &players[i];
        const SDL_FRect square = {p->x, p->y, SIZE, SIZE};
        if (!p->joined)
            continue;
        anyone = 1;
        /* A number and not only a colour: not everyone tells the colours apart. */
        SDL_SetRenderDrawColor(r, colours[i].r, colours[i].g, colours[i].b, 255);
        if (p->pad) {
            SDL_RenderDebugTextFormat(r, SAFE_X, SAFE_Y + 12.0f * i, "Player %d   %s: rumble", i + 1, south_of(p->pad));
            SDL_RenderFillRect(r, &square);
            SDL_SetRenderDrawColor(r, 14, 18, 36, 255);
        } else {
            SDL_RenderDebugTextFormat(r, SAFE_X, SAFE_Y + 12.0f * i, "Player %d   controller away", i + 1);
            SDL_RenderRect(r, &square); /* only its outline: nobody moves it */
        }
        SDL_RenderDebugTextFormat(r, p->x + 8, p->y + 8, "%d", i + 1);
    }
    if (!anyone) {
        SDL_SetRenderDrawColor(r, 240, 244, 255, 255);
        SDL_RenderDebugText(r, SAFE_X, SAFE_Y, "Connect a controller");
    }
    SDL_RenderPresent(r);
}

int main(int argc, char **argv)
{
    int windowed = argc > 1 && strcmp(argv[1], "--windowed") == 0;
    SDL_Window *window = NULL;
    SDL_Renderer *renderer = NULL;
    int running = 1;

    setvbuf(stdout, NULL, _IOLBF, 1024); /* each line at once, also into a file */
    SDL_SetAppMetadata("Two Players", "1.0.0", "org.example.TwoPlayers");
    if (!SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMEPAD) ||
        !SDL_CreateWindowAndRenderer("Two Players", 1280, 720, windowed ? SDL_WINDOW_RESIZABLE : SDL_WINDOW_FULLSCREEN,
                                     &window, &renderer)) {
        fprintf(stderr, "two-players: SDL cannot start: %s\n", SDL_GetError());
        SDL_Quit();
        return 1;
    }
    SDL_SetRenderLogicalPresentation(renderer, (int)WORLD_W, (int)WORLD_H, SDL_LOGICAL_PRESENTATION_LETTERBOX);
    SDL_SetRenderVSync(renderer, 1);
    SDL_HideCursor();

    Uint64 last = SDL_GetTicks();
    while (running) {
        SDL_Event e;
        while (SDL_PollEvent(&e)) {
            switch (e.type) {
            case SDL_EVENT_QUIT: /* SDL makes it from SIGTERM too, which is how the console stops a game */
                running = 0;
                break;
            case SDL_EVENT_KEY_DOWN:
                if (e.key.key == SDLK_ESCAPE && windowed) /* on the console a player leaves through the Guide button */
                    running = 0;
                break;
            case SDL_EVENT_GAMEPAD_ADDED: /* also at the start, for each controller that is there */
                controller_added(e.gdevice.which);
                break;
            case SDL_EVENT_GAMEPAD_REMOVED:
                controller_removed(e.gdevice.which);
                break;
            case SDL_EVENT_GAMEPAD_BUTTON_DOWN:
                button_down(&e.gbutton);
                break;
            default:
                break;
            }
        }
        Uint64 now = SDL_GetTicks();
        float seconds = SDL_min((float)(now - last) / 1000.0f, 0.1f); /* a long pause must not move anyone far */
        last = now;
        for (int i = 0; i < PLAYERS; i++)
            if (players[i].pad)
                move(&players[i], seconds);
        draw(renderer);
        SDL_Delay(2); /* never spin, even where vsync does nothing (no display) */
    }

    for (int i = 0; i < PLAYERS; i++)
        SDL_CloseGamepad(players[i].pad); /* NULL is fine */
    SDL_DestroyRenderer(renderer);
    SDL_DestroyWindow(window);
    SDL_Quit();
    puts("two-players: bye");
    return 0;
}
