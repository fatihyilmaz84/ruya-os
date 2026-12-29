/* SPDX-License-Identifier: CC0-1.0
 *
 * Two Players: who plays with which controller, in a game for one to four people.
 *  - a controller that appears is a player who joins, one that goes is a player who leaves: no "press A to join";
 *  - on RuyaOS player 2 is player 2 in the game too, whichever controller came first (ruya_input_seat); on a PC,
 *    where nobody knows, a controller takes the first free place;
 *  - a player whose controller went keeps the place, and goes on when it is back;
 *  - on RuyaOS the console says who sits where (ruya_players_update): each player has the colour they chose, and
 *    another person in a seat starts at zero, and the points from before stay on the screen as a result;
 *  - SDL names the button (A or Cross) and rumbles.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <SDL3/SDL.h>

#include "ruya-input.h"
#include "ruya-players.h"

#define PLAYERS 4
/* The world is 640x360 and SDL scales it to the screen: its 8 px font is 24 px at 1080p, the smallest text the guide
 * allows. Nothing that matters is outside the safe area. */
#define WORLD_W 640.0f
#define WORLD_H 360.0f
#define SAFE_X 32.0f
#define SAFE_Y 18.0f
#define RESULTS_X 440.0f
#define SIZE 24.0f
#define SPEED 160.0f /* a second */

struct player {
    int joined;       /* once; the place stays theirs */
    SDL_Gamepad *pad; /* NULL: no controller now */
    float x, y;
    int points;       /* one for each press of the bottom button */
    uint32_t person;  /* whose points they are: ruya_player.person, or 0 */
    uint32_t colour;  /* the one this person chose, 0xRRGGBB; 0: the game's own */
};

static struct player players[PLAYERS];
static ruya_players people; /* who sits where */
static int answered;        /* the console has said it once */

static struct result {
    int player, points;
} *results; /* of everybody who does not play any more, the last one at the end */
static int result_count;

/* What the console says of a place. NULL: it says that nobody sits there, or no console says anything. */
static const ruya_player *person_at(const struct player *p)
{
    for (int i = 0; people.source == RUYA_PLAYERS_CONSOLE && i < people.count; i++)
        if (people.player[i].slot == (int)(p - players) + 1)
            return &people.player[i];
    return NULL;
}

/* At the player's own spot, without a point. */
static void start(struct player *p)
{
    p->points = 0;
    p->x = WORLD_W * (float)(p - players + 1) / (PLAYERS + 1) - SIZE / 2;
    p->y = WORLD_H / 2;
}

/* The points of whoever played here stay as a result. */
static void put_aside(const struct player *p)
{
    struct result *more = p->points ? SDL_realloc(results, (size_t)(result_count + 1) * sizeof *more) : NULL;
    if (!more)
        return;
    results = more;
    results[result_count++] = (struct result){(int)(p - players) + 1, p->points};
}

/* Something changed in `people`. Somebody who is not there any more keeps what they had: the place is not drawn. */
static void look_who_changed(void)
{
    if (people.source != RUYA_PLAYERS_CONSOLE) {
        printf("two-players: %s\n", people.source == RUYA_PLAYERS_NOT_YET ? "asking who plays" : "no console: whoever has a controller plays");
        return;
    }
    for (int i = 0; i < people.count; i++) {
        const ruya_player *who = &people.player[i];
        struct player *p = &players[who->slot - 1];
        p->colour = who->color;
        /* Who played here before the console's first answer goes on: it only says who they are. */
        const int same = answered ? p->person == who->person : p->joined;
        p->person = who->person;
        if (same)
            continue;
        put_aside(p); /* another person may sit here now, whatever else is the same */
        start(p);
        printf("two-players: player %d starts at zero\n", who->slot);
    }
    answered = 1;
    printf("two-players: the console says:");
    for (int i = 0; i < people.count; i++)
        printf(" %d #%06x%s", people.player[i].slot, (unsigned)people.player[i].color, people.player[i].away ? " (away)" : "");
    putchar('\n');
}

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
        start(p);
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
    p->points++;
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

static void ink(SDL_Renderer *r, uint32_t colour)
{
    SDL_SetRenderDrawColor(r, (Uint8)(colour >> 16), (Uint8)(colour >> 8), (Uint8)colour, 255);
}

#define DARK 0x0e1224
#define LIGHT 0xf0f4ff

/* What can be read on a colour: any player may have chosen a dark one. */
static uint32_t readable_on(uint32_t colour)
{
    return ((colour >> 16 & 255) * 299 + (colour >> 8 & 255) * 587 + (colour & 255) * 114) / 1000 < 128 ? LIGHT : DARK;
}

static void draw(SDL_Renderer *r)
{
    static const uint32_t own_colours[PLAYERS] = {0x5abeff, 0xff826e, 0x82dc78, 0xffcd3c};
    int anyone = 0;
    ink(r, DARK);
    SDL_RenderClear(r);
    for (int i = 0; i < PLAYERS; i++) {
        const struct player *p = &players[i];
        const ruya_player *who = person_at(p);
        const uint32_t colour = p->colour ? p->colour : own_colours[i];
        const float line = SAFE_Y + 12.0f * i;
        const SDL_FRect square = {p->x, p->y, SIZE, SIZE}, dot = {SAFE_X, line, 8, 8};
        /* The console knows who left. Without one, a player whose controller went may come back. */
        if (!p->pad && !(people.source == RUYA_PLAYERS_CONSOLE ? who != NULL : p->joined))
            continue;
        anyone = 1;
        ink(r, colour);
        SDL_RenderFillRect(r, &dot);
        if (p->pad && !(who && who->away)) { /* a controller that ran flat is still there for SDL: the console knows */
            SDL_RenderFillRect(r, &square);
            ink(r, LIGHT);
            SDL_RenderDebugTextFormat(r, SAFE_X + 16, line, "Player %d   %s: rumble   points: %d", i + 1, south_of(p->pad), p->points);
            ink(r, readable_on(colour));
        } else {
            SDL_RenderRect(r, &square); /* only its outline: nobody moves it */
            ink(r, LIGHT);
            SDL_RenderDebugTextFormat(r, SAFE_X + 16, line, "Player %d   controller away", i + 1);
        }
        /* A number and not only a colour: not everyone tells the colours apart, and two players can have the same. */
        SDL_RenderDebugTextFormat(r, p->x + 8, p->y + 8, "%d", i + 1);
    }
    for (int i = 0; i < 3 && i < result_count; i++) { /* the last three, beside who plays now */
        const struct result *one = &results[result_count - 1 - i];
        ink(r, LIGHT);
        SDL_RenderDebugText(r, RESULTS_X, SAFE_Y, "Results");
        SDL_RenderDebugTextFormat(r, RESULTS_X, SAFE_Y + 12.0f * (i + 1), "Player %d: %d", one->player, one->points);
    }
    if (!anyone) {
        ink(r, LIGHT);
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
        if (ruya_players_update(&people) > 0) /* it never waits */
            look_who_changed();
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
    SDL_free(results);
    SDL_DestroyRenderer(renderer);
    SDL_DestroyWindow(window);
    SDL_Quit();
    puts("two-players: bye");
    return 0;
}
