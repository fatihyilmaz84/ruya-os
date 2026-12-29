/* SPDX-License-Identifier: CC0-1.0
 * The whole program without a screen: `make test`. SDL makes the controllers itself, and this file says which seat
 * each has, in the place of the SDK's ruya_input_seat. The controllers of the PC it runs on are left alone. SDL_Delay, which the program calls once a frame, is where the
 * test goes on. With PLAYERS_SHOTS=<folder> it saves a picture of each step. */
#define main players_main
#include "../src/main.c"
#undef main

#include <signal.h>
#include <stdarg.h>

void __real_SDL_Delay(Uint32);
SDL_Gamepad *__real_SDL_OpenGamepad(SDL_JoystickID);
bool __real_SDL_RenderDebugText(SDL_Renderer *, float, float, const char *);

static const char *what = "";
static void fail(int line, const char *text)
{
    fprintf(stderr, "test-players: line %d: %s (%s)\n", line, text, what);
    exit(1);
}
#define CHECK(condition) ((condition) ? (void)0 : fail(__LINE__, #condition))

/* --- The controllers ---------------------------------------------------------------------------- */

static struct { SDL_JoystickID id; int rumbles; } pads[8];
static int next_seat, asked, vanishes = -1; /* what the library says of the next controller, how often it was
                                                   asked, and which one goes meanwhile */

int ruya_input_seat(const char *path)
{
    (void)path; /* SDL has none for its own controllers */
    asked++;
    if (vanishes >= 0) CHECK(SDL_DetachVirtualJoystick(pads[vanishes].id));
    vanishes = -1;
    return next_seat;
}

/* The program opens every controller here: one that the test did not make is as good as gone. */
SDL_Gamepad *__wrap_SDL_OpenGamepad(SDL_JoystickID id)
{
    for (size_t n = 0; n < SDL_arraysize(pads); n++)
        if (pads[n].id == id) return __real_SDL_OpenGamepad(id);
    return NULL;
}

static bool SDLCALL rumbled(void *n, Uint16 low, Uint16 high)
{
    if (low || high) pads[(intptr_t)n].rumbles++;
    return true;
}

static void plug(int n, int seat, Uint16 vendor, Uint16 product)
{
    SDL_VirtualJoystickDesc desc;
    SDL_INIT_INTERFACE(&desc);
    desc.type = SDL_JOYSTICK_TYPE_GAMEPAD;
    desc.vendor_id = vendor;
    desc.product_id = product;
    desc.naxes = SDL_GAMEPAD_AXIS_COUNT;
    desc.nbuttons = SDL_GAMEPAD_BUTTON_COUNT;
    desc.userdata = (void *)(intptr_t)n;
    desc.Rumble = rumbled;
    next_seat = seat;
    asked = 0;
    pads[n].rumbles = 0;
    pads[n].id = SDL_AttachVirtualJoystick(&desc);
    CHECK(pads[n].id != 0);
}

static void unplug(int n)
{
    CHECK(SDL_DetachVirtualJoystick(pads[n].id));
}

static void press(int n, bool down)
{
    CHECK(SDL_SetJoystickVirtualButton(SDL_GetJoystickFromID(pads[n].id), SDL_GAMEPAD_BUTTON_SOUTH, down));
}

static void push(int n, Sint16 x)
{
    CHECK(SDL_SetJoystickVirtualAxis(SDL_GetJoystickFromID(pads[n].id), SDL_GAMEPAD_AXIS_LEFTX, x));
}

/* --- What the player sees ------------------------------------------------------------------------ */

static char screen[1024]; /* the texts of the last whole frame, a line each */
static char frame[1024];

bool __wrap_SDL_RenderDebugText(SDL_Renderer *r, float x, float y, const char *text)
{
    float right = x + 8 * (float)strlen(text);
    CHECK(x >= SAFE_X && y >= SAFE_Y && right <= WORLD_W - SAFE_X && y + 8 <= WORLD_H - SAFE_Y);
    CHECK(strlen(frame) + strlen(text) + 2 < sizeof frame);
    strcat(strcat(frame, text), "\n");
    return __real_SDL_RenderDebugText(r, x, y, text);
}

bool __wrap_SDL_RenderDebugTextFormat(SDL_Renderer *r, float x, float y, const char *format, ...)
{
    char text[200];
    va_list ap;
    va_start(ap, format);
    vsnprintf(text, sizeof text, format, ap);
    va_end(ap);
    return __wrap_SDL_RenderDebugText(r, x, y, text);
}

static int sees(const char *text)
{
    return strstr(screen, text) != NULL;
}

/* The place of a controller, from 1; 0: it has none. */
static int place(int n)
{
    struct player *p = player_with(pads[n].id);
    return p ? (int)(p - players) + 1 : 0;
}

/* --- The steps: each looks at what the one before did ------------------------------------------- */

enum { A, B, C, D, E };
#define XBOX 0x045e, 0x028e
#define DUALSENSE 0x054c, 0x0ce6

static float x_before;

static void nobody(void)
{
    CHECK(strcmp(screen, "Connect a controller\n") == 0);
    plug(A, 0, XBOX);
}
static void one_on_a_pc(void)
{
    CHECK(place(A) == 1 && asked == 1);
    CHECK(sees("Player 1   A: rumble") && !sees("Connect") && !sees("Player 2"));
    plug(B, 0, DUALSENSE);
}
static void two_on_a_pc(void)
{
    CHECK(place(A) == 1 && place(B) == 2 && asked == 1);
    CHECK(sees("Player 2   Cross: rumble"));
    press(B, true);
}
static void two_presses(void)
{
    CHECK(pads[B].rumbles == 1 && pads[A].rumbles == 0);
    press(B, false);
    x_before = players[0].x;
    push(B, -32768);
}
static void two_moves(void)
{
    CHECK(players[1].x == SAFE_X && players[0].x == x_before); /* to the edge of the safe area, and only the own square */
    push(B, 6000); /* inside the dead zone */
    unplug(A);
}
static void one_away(void)
{
    CHECK(place(A) == 0 && place(B) == 2 && players[0].joined);
    CHECK(sees("Player 1   controller away") && sees("Player 2   Cross: rumble"));
    CHECK(players[1].x == SAFE_X);
    players[0].x = 300;
    plug(C, 0, XBOX);
}
static void one_back(void)
{
    CHECK(place(C) == 1 && players[0].x == 300); /* the same player, where they were */
    CHECK(sees("Player 1   A: rumble") && !sees("away"));
    unplug(B);
    unplug(C);
}
static void console(void)
{
    CHECK(!players[0].pad && !players[1].pad);
    memset(players, 0, sizeof players); /* a new game, on RuyaOS */
    plug(D, 2, XBOX);
    vanishes = D;
}
static void one_gone_at_once(void)
{
    CHECK(asked == 1 && !players[1].joined); /* it went while its seat was read: nobody joined */
    CHECK(sees("Connect a controller"));
    plug(A, 3, XBOX);
}
static void three_first(void)
{
    CHECK(place(A) == 3 && sees("Player 3   A: rumble") && !sees("Player 1"));
    plug(B, 1, XBOX);
}
static void then_one(void)
{
    CHECK(place(A) == 3 && place(B) == 1);
    plug(C, 1, XBOX); /* any program can make a controller that says seat 1: the player who has it stays */
}
static void same_seat(void)
{
    CHECK(place(B) == 1 && place(C) == 2);
    unplug(A);
    plug(D, 4, XBOX);
}
static void four_is_four(void)
{
    CHECK(place(D) == 4 && !players[2].pad && sees("Player 3   controller away"));
    plug(A, 3, DUALSENSE); /* the player goes on with another kind of controller */
}
static void three_back(void)
{
    CHECK(place(A) == 3 && sees("Player 3   Cross: rumble"));
    plug(E, 0, XBOX);
}
static void a_fifth(void)
{
    CHECK(asked == 1 && place(E) == 0);
    CHECK(place(A) == 3 && place(B) == 1 && place(C) == 2 && place(D) == 4);
    unplug(C);
}
static void the_fifth_plays(void)
{
    CHECK(place(E) == 2 && sees("Player 2   A: rumble")); /* without being plugged in again */
    CHECK(place(A) == 3 && place(B) == 1 && place(D) == 4);
    raise(SIGTERM); /* the console stops the game */
}

#define STEP(name) {name, #name}
static const struct { void (*run)(void); const char *name; } steps[] = {
    STEP(nobody), STEP(one_on_a_pc), STEP(two_on_a_pc), STEP(two_presses), STEP(two_moves), STEP(one_away), STEP(one_back),
    STEP(console), STEP(one_gone_at_once), STEP(three_first), STEP(then_one), STEP(same_seat), STEP(four_is_four), STEP(three_back), STEP(a_fifth),
    STEP(the_fifth_plays),
};
static size_t at;

static void shoot(void)
{
    const char *folder = getenv("PLAYERS_SHOTS");
    char path[512];
    SDL_Window **windows = SDL_GetWindows(NULL);
    if (folder) {
        SDL_Surface *picture = SDL_RenderReadPixels(SDL_GetRenderer(windows[0]), NULL);
        snprintf(path, sizeof path, "%s/%02d-%s.png", folder, (int)at, what);
        CHECK(picture && SDL_SavePNG(picture, path));
        SDL_DestroySurface(picture);
    }
    SDL_free(windows);
}

/* A step every 200 ms: time for SDL to see what the last one did, and for a square to cross the world. */
void __wrap_SDL_Delay(Uint32 ms)
{
    static Uint64 next;
    strcpy(screen, frame);
    frame[0] = '\0';
    __real_SDL_Delay(ms);
    if (SDL_GetTicks() < next)
        return;
    CHECK(at < SDL_arraysize(steps)); /* it did not stop */
    what = steps[at].name;
    shoot();
    steps[at++].run();
    next = SDL_GetTicks() + (steps[at - 1].run == two_presses ? 3000 : 200);
}

int main(void)
{
    static char *argv[] = {"two-players", "--windowed", NULL};
    setenv("SDL_VIDEO_DRIVER", "dummy", 1);
    setenv("SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS", "1", 1); /* the dummy window may have no focus */
    setenv("SDL_JOYSTICK_HIDAPI", "0", 1);
    CHECK(players_main(2, argv) == 0);
    CHECK(at == SDL_arraysize(steps));
    puts("test-players: ok");
    return 0;
}
