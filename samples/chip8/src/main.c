/* SPDX-License-Identifier: CC0-1.0
 *
 * chip8: a tiny CHIP-8 emulator that plays a ROM the player gives it through the console's ROM
 * door (org.ruyaos.Platform1.Roms, experimental). It does what the RuyaOS developer guide asks of
 * a game and of an emulator:
 *  - full screen, drawn for 1920x1080 and scaled, inside the safe area;
 *  - a controller (any SDL gamepad, hot-plugged) through SDL's gamepad API, the keyboard as a
 *    fallback; it never sees the Guide button (the console pauses the game itself);
 *  - the ROM through ruya-roms (sdk/): the one it was started with, else a pick of the player;
 *  - one save state per ROM, through ruya-saves (sdk/), named by the record's SHA-1;
 *  - Platform1.Lifecycle: it registers, saves and answers SaveDone on Stopping; SIGTERM saves too.
 *
 *     chip8                  the ROM it was started with, else ask the player
 *     chip8 --pick           ask the player to pick one ROM of chip8
 *     chip8 --held           only the ROM it was started with
 *     chip8 --rom PATH       play the ROM in that file, or in /proc/self/fd/<n>: what a .play port
 *                            gets as ${rom} (samples/hello-recomp). No bus at all
 *     chip8 --windowed       a window, and Esc quits (a test window; the console has the Guide)
 *     chip8 --headless N     no window, no SDL: run N frames of 60 Hz, save, print the display's
 *                            hash and exit; N = -1 runs until Stopping or SIGTERM (what the tests
 *                            of tests/session.sh use)
 *
 * Its own bus code is Platform1.Lifecycle alone. It talks to the system bus, as an app does on a console
 * (through its one permission, --system-talk-name=org.ruyaos.Platform1). Off the console, `make test` points the system bus at
 * a private bus with the developer mock on it (DBUS_SYSTEM_BUS_ADDRESS).
 *
 * Exit status: 0, also when there is no ROM to play (no service, the player chose none, a ROM that
 * is not a single small file: it says so and leaves); 1 when it cannot start (no window, or the
 * --rom file cannot be played: one line on stderr); 2 for a wrong command line.
 */
#include <errno.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include <SDL3/SDL.h>
#include <systemd/sd-bus.h>

#include "chip8.h"
#include "ask-replace.h"
#include "ruya-roms.h"
#include "ruya-saves.h"

#define PLATFORM "org.ruyaos.Platform1"
#define PLATFORM_PATH "/org/ruyaos/Platform1"
#define LIFECYCLE "org.ruyaos.Platform1.Lifecycle"

#define SYSTEM_ID "chip8" /* the systems.toml id */
#define MESSAGE 160
#define SAFE_Y 54.0f      /* 5 % of the 1080 rows stay free at the top and bottom (docs/specs/04) */
#define PIXEL 24.0f       /* one CHIP-8 pixel is 24 x 24 of the 1920 x 1080 canvas */
#define FRAME_NS (1000000000ull / 60)
#define MAX_CATCH_UP 5 /* frames run in one go after a slow one: a freeze never replays */

static volatile sig_atomic_t g_terminate;
static int g_stopping; /* a Stopping came: save, then SaveDone */

static void on_term(int sig)
{
    (void)sig;
    g_terminate = 1; /* only set a flag here; the main loop does the work */
}

/* --- Platform1.Lifecycle: register once, save on Stopping (samples/platform-demo) ---------- */

static int on_lifecycle(sd_bus_message *m, void *userdata, sd_bus_error *ret_error)
{
    const char *member = sd_bus_message_get_member(m);
    (void)userdata;
    (void)ret_error;
    if (!member)
        return 0;
    if (strcmp(member, "Background") == 0) {
        printf("Background: kept running behind Home\n");
    } else if (strcmp(member, "Resume") == 0) {
        uint64_t frozen_ms = 0;
        if (sd_bus_message_read(m, "t", &frozen_ms) >= 0)
            printf("Resume: in front again, frozen for %llu ms\n", (unsigned long long)frozen_ms);
    } else if (strcmp(member, "Stopping") == 0) {
        uint32_t deadline_ms = 0;
        if (sd_bus_message_read(m, "u", &deadline_ms) >= 0)
            printf("Stopping: saving, %u ms left\n", (unsigned)deadline_ms);
        g_stopping = 1; /* the main loop saves and answers */
    }
    return 0;
}

/* Registers once, after start. 1 when there are lifecycle events for us, 0 when not (no service,
 * or not "ok"): the game runs on without them. */
static int lifecycle_register(sd_bus *bus)
{
    sd_bus_message *reply = NULL;
    sd_bus_error error = SD_BUS_ERROR_NULL;
    const char *status = NULL;
    int r;

    /* The match first, so no signal is missed between Register and it. */
    r = sd_bus_match_signal(bus, NULL, PLATFORM, PLATFORM_PATH, LIFECYCLE, NULL, on_lifecycle, NULL);
    if (r >= 0)
        r = sd_bus_call_method(bus, PLATFORM, PLATFORM_PATH, LIFECYCLE, "Register", &error, &reply, "");
    if (r >= 0)
        r = sd_bus_message_read(reply, "s", &status);
    if (r < 0) {
        if (sd_bus_error_has_name(&error, SD_BUS_ERROR_SERVICE_UNKNOWN))
            printf("no Platform service: running without lifecycle events\n");
        else
            printf("Register failed (%s): running without lifecycle events\n",
                   error.message ? error.message : strerror(-r));
    } else {
        printf("Register: %s\n", status);
    }
    r = r >= 0 && strcmp(status, "ok") == 0;
    sd_bus_error_free(&error);
    sd_bus_message_unref(reply);
    return r;
}

/* After the data is on disk: the console's wait ends. */
static void lifecycle_save_done(sd_bus *bus)
{
    sd_bus_message *reply = NULL;
    sd_bus_error error = SD_BUS_ERROR_NULL;
    const char *status = NULL;
    int r = sd_bus_call_method(bus, PLATFORM, PLATFORM_PATH, LIFECYCLE, "SaveDone", &error, &reply, "");
    if (r >= 0 && sd_bus_message_read(reply, "s", &status) >= 0)
        printf("SaveDone: %s\n", status);
    else
        printf("SaveDone failed: %s\n", error.message ? error.message : strerror(-r));
    sd_bus_error_free(&error);
    sd_bus_message_unref(reply);
}

/* What is kept of the player's ROM: the file is closed once it is read. */
struct rom {
    char id[33];     /* the console's entry id: random, so never the name of a save */
    char sha1[41];   /* the record's: the name of its saves; "" for a ROM from a path */
    char title[256];
    uint8_t bytes[4096 - 0x200]; /* what CHIP-8's memory has room for */
    size_t len;
};

/* --- The save: one state per ROM -------------------------------------------------------------- */

/* It is a state, not a save: a copy of the whole machine, which only a build with the same layout can
 * load. COMPAT names that layout; raise its number when chip8_serialise changes. */
#define STATE_SLOT "resume"
#define COMPAT "chip8-1"

/* The states of this ROM. The name is the record's SHA-1, never the entry id (random) and never a hash
 * made here (the record's leaves a copier header out). A ROM from a path has no record: its folder is
 * the app's own id for it, the CRC-32 of its bytes. */
static int open_states(const struct rom *rom, const Chip8 *m, ruya_saves **saves)
{
    static const char *const accepts[] = {COMPAT, NULL};
    const ruya_saves_options options = {.accepts = accepts};
    char game[16];
    snprintf(game, sizeof game, "crc-%08x", (unsigned)m->rom_crc);
    return rom->sha1[0] ? ruya_saves_open_rom(rom->sha1, SYSTEM_ID, rom->title, &options, saves)
                        : ruya_saves_open(game, &options, saves);
}

/* Restores the state of this ROM into `m`: 0, 1 (the last one was damaged: the one before it) or a
 * negative errno, when `m` is as it was. */
static int load_state(ruya_saves *saves, Chip8 *m)
{
    Chip8 saved;
    void *data = NULL;
    size_t len = 0;
    int r = ruya_saves_read(saves, RUYA_STATE, STATE_SLOT, &data, &len);
    if (r >= 0 && (chip8_restore(&saved, data, len) != 0 || saved.rom_crc != m->rom_crc || saved.rom_len != m->rom_len))
        r = -EBADMSG; /* whole, but not a machine of this ROM */
    if (r >= 0) {
        saved.keys = 0;
        *m = saved;
    }
    free(data);
    return r;
}

static void save_state(ruya_saves *saves, const struct rom *rom, const Chip8 *m, const char *why)
{
    uint8_t buf[CHIP8_SAVE_SIZE];
    size_t n = chip8_serialise(m, buf, sizeof buf);
    ruya_save_info info = {.kind = RUYA_STATE, .slot = STATE_SLOT, .title = "Where you stopped", .autosave = 1,
                           .compat = COMPAT};
    ruya_saves *again = NULL;
    int err = saves ? 0 : open_states(rom, m, &again); /* it could not be opened at the start */
    if (err >= 0)
        err = ruya_saves_write(saves ? saves : again, &info, buf, n);
    ruya_saves_close(again);
    if (err >= 0)
        printf("saved %s (%s)\n", STATE_SLOT, why);
    else
        fprintf(stderr, "chip8: cannot save: %s\n", strerror(-err));
    fflush(stdout);
}

/* --- The ROM: the door, then the machine ---------------------------------------------------- */

enum mode { MODE_DEFAULT, MODE_PICK, MODE_HELD };

struct app {
    sd_bus *bus;
    int windowed;
    int headless;
    SDL_Window *window;
    SDL_Renderer *renderer;
    SDL_Gamepad *pad;
    SDL_AudioStream *audio;
};

static void text(SDL_Renderer *r, float x, float y, const char *fmt, ...) SDL_PRINTF_VARARG_FUNC(4);
static void text(SDL_Renderer *r, float x, float y, const char *fmt, ...)
{
    char line[200];
    va_list ap;
    va_start(ap, fmt);
    SDL_vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    /* The built-in font is 8 px; at scale 3 it is 24 px, the smallest text the guide allows. */
    SDL_SetRenderScale(r, 3.0f, 3.0f);
    SDL_RenderDebugText(r, x / 3.0f, y / 3.0f, line);
    SDL_SetRenderScale(r, 1.0f, 1.0f);
}

/* One line of text on a plain screen. */
static void draw_message(struct app *a, const char *line)
{
    SDL_SetRenderDrawColor(a->renderer, 14, 18, 36, 255);
    SDL_RenderClear(a->renderer);
    SDL_SetRenderDrawColor(a->renderer, 240, 244, 255, 255);
    text(a->renderer, 96.0f, 480.0f, "%s", line);
    SDL_RenderPresent(a->renderer);
}

/* A gamepad that plugs in at any time (hot-plug). */
static void handle_pad_event(struct app *a, const SDL_Event *e)
{
    if (e->type == SDL_EVENT_GAMEPAD_ADDED && !a->pad) {
        a->pad = SDL_OpenGamepad(e->gdevice.which);
        printf("chip8: controller connected: %s\n", a->pad ? SDL_GetGamepadName(a->pad) : "?");
    } else if (e->type == SDL_EVENT_GAMEPAD_REMOVED && a->pad && SDL_GetGamepadID(a->pad) == e->gdevice.which) {
        SDL_CloseGamepad(a->pad);
        a->pad = NULL;
        printf("chip8: controller removed\n");
    }
}

/* Keeps the window alive and says what is going on (`line`) while the app waits for the console or
 * for the player. 1 to go on, 0 when the app is told to stop. */
static int wait_events(struct app *a, const char *line)
{
    if (!a->headless) {
        SDL_Event e;
        while (SDL_PollEvent(&e)) {
            if (e.type == SDL_EVENT_QUIT)
                g_terminate = 1;
            handle_pad_event(a, &e);
        }
        draw_message(a, line);
        SDL_Delay(10); /* also without vsync the wait takes no whole core */
    }
    return !g_terminate && !g_stopping;
}

/* Shows a plain sentence until a button, a key, SIGTERM or 15 s, then returns: the app leaves
 * cleanly after it. */
static void show_message(struct app *a, const char *message)
{
    Uint64 until = SDL_GetTicks() + 15000;
    printf("chip8: %s\n", message);
    fflush(stdout);
    while (!a->headless && !g_terminate && !g_stopping && SDL_GetTicks() < until) {
        SDL_Event e;
        int done = 0;
        while (SDL_PollEvent(&e)) {
            handle_pad_event(a, &e);
            if (e.type == SDL_EVENT_QUIT || e.type == SDL_EVENT_GAMEPAD_BUTTON_DOWN ||
                (e.type == SDL_EVENT_KEY_DOWN && !e.key.repeat))
                done = 1;
        }
        if (done)
            break;
        draw_message(a, message);
        if (a->bus) {
            while (sd_bus_process(a->bus, NULL) > 0)
                ;
        }
        SDL_Delay(50);
    }
}

/* The state there is could not be loaded (`err`), and may still be good: another version made it, or no
 * memory was left. So a new game does not save over it unless the player says so. 1: they do. */
static int ask_replace(struct app *a, ruya_saves *saves, int err)
{
    struct ask question;
    enum ask_answer answer = ASK_NONE;
    ask_start(&question, "Where you stopped", err, saves, RUYA_STATE, STATE_SLOT);
    printf("chip8: %s could not be loaded. %s\n", question.what, question.why);
    fflush(stdout);
    while (!a->headless && answer == ASK_NONE && !g_terminate && !g_stopping) {
        SDL_Event e;
        while (answer == ASK_NONE && SDL_PollEvent(&e)) {
            handle_pad_event(a, &e);
            if (e.type == SDL_EVENT_QUIT)
                g_terminate = 1;
            answer = ask_event(&question, &e);
        }
        ask_draw(a->renderer, &question, a->pad != NULL);
        SDL_RenderPresent(a->renderer);
        if (a->bus) {
            while (sd_bus_process(a->bus, NULL) > 0)
                ;
        }
        SDL_Delay(10);
    }
    return answer == ASK_REPLACE;
}

static void pump_bus(sd_bus *bus, int *alive)
{
    int r;
    if (!bus || !*alive)
        return;
    while ((r = sd_bus_process(bus, NULL)) > 0)
        ;
    if (r < 0) {
        printf("lost the bus (%s): running without lifecycle events\n", strerror(-r));
        *alive = 0;
    }
}

/* The game's one file into `rom`, and what its save is named by. 0, or 1 with `message`. */
static int load_rom(ruya_rom *from, struct rom *rom, char *message, size_t cap)
{
    const ruya_rom_info *info = ruya_roms_info(from);
    void *data = NULL;
    size_t len = 0;
    int r;
    if (info->members != 1) {
        snprintf(message, cap, "That is not a single CHIP-8 file, so it cannot be played.");
        return 1;
    }
    r = ruya_roms_read(from, 0, sizeof rom->bytes, &data, &len);
    if (r == -EFBIG)
        snprintf(message, cap, "That game is too big for CHIP-8 (%zu bytes at most).", sizeof rom->bytes);
    else if (r < 0)
        snprintf(message, cap, "The game could not be read: %s.", strerror(-r));
    else if (len == 0)
        snprintf(message, cap, "That game is empty.");
    if (r < 0 || len == 0) {
        free(data);
        return 1;
    }
    memcpy(rom->bytes, data, len);
    rom->len = len;
    free(data);
    if (info->id)
        snprintf(rom->id, sizeof rom->id, "%s", info->id);
    else /* from a path: made of its content, since a path or an fd number says nothing about the game */
        snprintf(rom->id, sizeof rom->id, "%08x%024x", (unsigned)chip8_crc32(rom->bytes, len), 0u);
    snprintf(rom->sha1, sizeof rom->sha1, "%s", info->sha1 ? info->sha1 : "");
    snprintf(rom->title, sizeof rom->title, "%s", info->title ? info->title : "");
    return 0;
}

/* Why the console gave no ROM, for the player. */
static const char *no_rom(int err)
{
    switch (err) {
    case -ENOSYS: return "There is no console to ask for a game, so there is nothing to play.";
    case -ECANCELED: return "No game was chosen, so there is nothing to play.";
    case -ENOENT: return "No CHIP-8 game was given to this app.";
    case -ENODEV: return "That game is on a drive that is not connected, or the drive no longer has it.";
    case -EBUSY: return "The console is busy; try again shortly.";
    case -EACCES: return "The console did not give this app that game.";
    case -EPERM: return "The console does not know this app as one that a player started, so it gives it no game.";
    default: return "The console did not answer, so there is no game to play.";
    }
}

/* The ROM from the console: ruya-roms asks, and the window lives on meanwhile. 0 with the ROM, 1 with `message`. */
static int get_rom(struct app *a, enum mode mode, struct rom *rom, char *message, size_t cap)
{
    ruya_roms_ask *ask = NULL;
    ruya_rom *from = NULL;
    int alive = a->bus != NULL;
    int r = mode == MODE_HELD   ? ruya_roms_started(SYSTEM_ID, &ask)
            : mode == MODE_PICK ? ruya_roms_pick(SYSTEM_ID, &ask)
                                : ruya_roms_started_or_pick(SYSTEM_ID, &ask);
    while (r == 0) {
        pump_bus(a->bus, &alive); /* the console may stop us while we wait */
        if (!wait_events(a, "Loading")) {
            ruya_roms_ask_free(ask); /* the console closes its card */
            snprintf(message, cap, "Stopped before a game was chosen.");
            return 1;
        }
        r = a->headless ? ruya_roms_wait(ask, 100) : ruya_roms_poll(ask);
    }
    if (r > 0)
        r = ruya_roms_take(ask, &from);
    ruya_roms_ask_free(ask);
    if (r < 0) {
        snprintf(message, cap, "%s", no_rom(r));
        return 1;
    }
    r = load_rom(from, rom, message, cap);
    ruya_roms_close(from); /* its bytes are ours now, and an open ROM would block the player's Eject */
    return r;
}

/* The ROM from a file. The ask is over at once. */
static int get_file(const char *path, struct rom *rom, char *message, size_t cap)
{
    ruya_roms_ask *ask = NULL;
    ruya_rom *from = NULL;
    int r = ruya_roms_from_path(path, &ask);
    if (r == 0)
        r = ruya_roms_take(ask, &from);
    ruya_roms_ask_free(ask);
    if (r < 0) {
        snprintf(message, cap, "Cannot open %s: %s.", path, strerror(-r));
        return 1;
    }
    r = load_rom(from, rom, message, cap);
    ruya_roms_close(from);
    return r;
}

/* --- Input: the controller and the keyboard to CHIP-8's 16 keys ------------------------------ */

/* The README has the table. CHIP-8's keypad is 1 2 3 C / 4 5 6 D / 7 8 9 E / A 0 B F. */
static unsigned pad_keys(SDL_Gamepad *pad)
{
    static const struct {
        SDL_GamepadButton button;
        unsigned key;
    } map[] = {
        {SDL_GAMEPAD_BUTTON_DPAD_UP, 2},       {SDL_GAMEPAD_BUTTON_DPAD_LEFT, 4}, {SDL_GAMEPAD_BUTTON_DPAD_RIGHT, 6},
        {SDL_GAMEPAD_BUTTON_DPAD_DOWN, 8},     {SDL_GAMEPAD_BUTTON_SOUTH, 5},     {SDL_GAMEPAD_BUTTON_EAST, 0},
        {SDL_GAMEPAD_BUTTON_WEST, 1},          {SDL_GAMEPAD_BUTTON_NORTH, 3},     {SDL_GAMEPAD_BUTTON_LEFT_SHOULDER, 7},
        {SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER, 9}, {SDL_GAMEPAD_BUTTON_BACK, 0xC},   {SDL_GAMEPAD_BUTTON_START, 0xD},
        {SDL_GAMEPAD_BUTTON_LEFT_STICK, 0xE},  {SDL_GAMEPAD_BUTTON_RIGHT_STICK, 0xF},
    };
    unsigned keys = 0;
    for (size_t i = 0; i < sizeof map / sizeof map[0]; i++)
        if (SDL_GetGamepadButton(pad, map[i].button))
            keys |= 1u << map[i].key;
    /* The left stick acts as a button here (a key is down or up), so its threshold is half the
     * travel; that is not the 20 % dead zone of controller-input.md rule 5, which is for a stick
     * that moves something by how far it is pushed. The triggers use the same half-way point. */
    if (SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFTX) < -16384)
        keys |= 1u << 4;
    if (SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFTX) > 16384)
        keys |= 1u << 6;
    if (SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFTY) < -16384)
        keys |= 1u << 2;
    if (SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFTY) > 16384)
        keys |= 1u << 8;
    if (SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_LEFT_TRIGGER) > 16384)
        keys |= 1u << 0xA;
    if (SDL_GetGamepadAxis(pad, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER) > 16384)
        keys |= 1u << 0xB;
    return keys;
}

/* The usual PC layout: the left block of the keyboard is the keypad. */
static unsigned keyboard_keys(void)
{
    static const struct {
        SDL_Scancode code;
        unsigned key;
    } map[] = {
        {SDL_SCANCODE_1, 1}, {SDL_SCANCODE_2, 2}, {SDL_SCANCODE_3, 3}, {SDL_SCANCODE_4, 0xC},
        {SDL_SCANCODE_Q, 4}, {SDL_SCANCODE_W, 5}, {SDL_SCANCODE_E, 6}, {SDL_SCANCODE_R, 0xD},
        {SDL_SCANCODE_A, 7}, {SDL_SCANCODE_S, 8}, {SDL_SCANCODE_D, 9}, {SDL_SCANCODE_F, 0xE},
        {SDL_SCANCODE_Z, 0xA}, {SDL_SCANCODE_X, 0}, {SDL_SCANCODE_C, 0xB}, {SDL_SCANCODE_V, 0xF},
    };
    const bool *down = SDL_GetKeyboardState(NULL);
    unsigned keys = 0;
    for (size_t i = 0; i < sizeof map / sizeof map[0]; i++)
        if (down[map[i].code])
            keys |= 1u << map[i].key;
    return keys;
}

/* --- Screen and sound ------------------------------------------------------------------------ */

static void draw_machine(struct app *a, const Chip8 *m)
{
    static SDL_FRect lit[CHIP8_W * CHIP8_H];
    int n = 0;
    SDL_FRect board = {(1920.0f - CHIP8_W * PIXEL) / 2, (1080.0f - CHIP8_H * PIXEL) / 2, CHIP8_W * PIXEL,
                       CHIP8_H * PIXEL};
    for (int y = 0; y < CHIP8_H; y++)
        for (int x = 0; x < CHIP8_W; x++)
            if (m->fb[y * CHIP8_W + x])
                lit[n++] = (SDL_FRect){board.x + x * PIXEL, board.y + y * PIXEL, PIXEL, PIXEL};
    SDL_SetRenderDrawColor(a->renderer, 14, 18, 36, 255);
    SDL_RenderClear(a->renderer);
    SDL_SetRenderDrawColor(a->renderer, 4, 6, 14, 255);
    SDL_RenderFillRect(a->renderer, &board);
    SDL_SetRenderDrawColor(a->renderer, 240, 244, 255, 255);
    SDL_RenderFillRects(a->renderer, lit, n);
    SDL_SetRenderDrawColor(a->renderer, 150, 160, 190, 255);
    text(a->renderer, 96.0f, SAFE_Y, "CHIP-8");
    SDL_RenderPresent(a->renderer);
}

/* The beep: a 440 Hz square wave, one frame of it queued while the sound timer runs. Audio is
 * optional; no device, no sound. */
static void open_audio(struct app *a)
{
    SDL_SetHint(SDL_HINT_AUDIO_DEVICE_STREAM_ROLE, "game"); /* the console can tell a game from a video */
    SDL_AudioSpec spec = {SDL_AUDIO_F32, 1, 48000};
    a->audio = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, NULL, NULL);
    if (a->audio)
        SDL_ResumeAudioStreamDevice(a->audio);
    else
        fprintf(stderr, "chip8: no audio output (%s)\n", SDL_GetError());
}

static void beep_frame(struct app *a)
{
    static float phase;
    float wave[800]; /* 1/60 s at 48 kHz */
    if (!a->audio || SDL_GetAudioStreamQueued(a->audio) > (int)sizeof wave * 2)
        return;
    for (int i = 0; i < 800; i++) {
        wave[i] = phase < 0.5f ? 0.1f : -0.1f;
        phase += 440.0f / 48000.0f;
        if (phase >= 1.0f)
            phase -= 1.0f;
    }
    SDL_PutAudioStreamData(a->audio, wave, sizeof wave);
}

/* --- The two loops --------------------------------------------------------------------------- */

/* No window, no SDL: `frames` frames of 60 Hz (-1: until Stopping or SIGTERM, paced in real
 * time), then the display's hash. What a test compares. */
static void run_headless(struct app *a, Chip8 *m, long frames)
{
    int alive = a->bus != NULL;
    long f;
    for (f = 0; (frames < 0 || f < frames) && !g_terminate && !g_stopping; f++) {
        int err = chip8_frame(m);
        if (err != CHIP8_OK) {
            printf("chip8: %s\n", chip8_error_text(err));
            break;
        }
        pump_bus(a->bus, &alive);
        if (frames < 0) {
            if (alive)
                sd_bus_wait(a->bus, 16000);
            else
                usleep(16000);
        }
    }
    printf("display hash: %08x after %ld frames\n", (unsigned)chip8_display_hash(m), f);
}

/* The window: frames at 60 Hz on the clock, input every pass, the picture after. 0, or 1 when the
 * ROM stopped itself (the message is shown). */
static int run_window(struct app *a, Chip8 *m)
{
    Uint64 last = SDL_GetTicksNS(), acc = 0;
    int alive = a->bus != NULL, running = 1;
    while (running && !g_terminate && !g_stopping) {
        SDL_Event e;
        Uint64 now = SDL_GetTicksNS(), dt = now - last;
        unsigned keys;
        int frames = 0;

        last = now;
        while (SDL_PollEvent(&e)) {
            handle_pad_event(a, &e);
            if (e.type == SDL_EVENT_QUIT)
                running = 0;
            /* A player leaves through the Guide: Esc quits only in a test window. */
            if (e.type == SDL_EVENT_KEY_DOWN && e.key.key == SDLK_ESCAPE && a->windowed)
                running = 0;
        }
        /* With a controller, ignore the keys (rule 6): outside the game the pad also types arrow keys. */
        keys = a->pad ? pad_keys(a->pad) : keyboard_keys();
        for (unsigned k = 0; k < 16; k++)
            chip8_key(m, k, (keys >> k) & 1u);

        /* A long gap (a freeze, a slow frame) must not replay: at most MAX_CATCH_UP frames. */
        acc += dt;
        while (acc >= FRAME_NS && frames < MAX_CATCH_UP) {
            int err = chip8_frame(m);
            if (err != CHIP8_OK) {
                char line[MESSAGE];
                snprintf(line, sizeof line, "The game stopped: %s.", chip8_error_text(err));
                show_message(a, line);
                return 1;
            }
            if (chip8_beeping(m))
                beep_frame(a);
            acc -= FRAME_NS;
            frames++;
        }
        if (frames == MAX_CATCH_UP)
            acc = 0;
        draw_machine(a, m);
        pump_bus(a->bus, &alive);
        SDL_Delay(2); /* never spin, even where vsync does nothing (no display) */
    }
    return 0;
}

int main(int argc, char **argv)
{
    enum mode mode = MODE_DEFAULT;
    struct app app;
    struct rom *rom = calloc(1, sizeof *rom);
    ruya_saves *saves = NULL;
    Chip8 *m = malloc(sizeof *m);
    char message[MESSAGE];
    long frames = 0;
    const char *rom_path = NULL;
    struct sigaction sa;
    int i, from, may_save, answered = 0;

    memset(&app, 0, sizeof app);
    app.headless = 0;
    for (i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--pick") == 0)
            mode = MODE_PICK;
        else if (strcmp(argv[i], "--held") == 0)
            mode = MODE_HELD;
        else if (strcmp(argv[i], "--rom") == 0 && i + 1 < argc)
            rom_path = argv[++i];
        else if (strcmp(argv[i], "--windowed") == 0)
            app.windowed = 1;
        else if (strcmp(argv[i], "--headless") == 0 && i + 1 < argc) {
            app.headless = 1;
            frames = atol(argv[++i]);
        } else {
            fprintf(stderr, "usage: chip8 [--pick | --held | --rom PATH] [--windowed] [--headless FRAMES]\n");
            return 2;
        }
    }
    if (rom_path && mode != MODE_DEFAULT) {
        fprintf(stderr, "usage: --rom PATH goes with neither --pick nor --held\n");
        return 2;
    }
    if (!rom || !m)
        return 1;
    /* The file first: a port that cannot read its ROM fails before it opens a window. */
    if (rom_path && get_file(rom_path, rom, message, sizeof message) != 0) {
        fprintf(stderr, "chip8: %s\n", message);
        return 1;
    }
    setvbuf(stdout, NULL, _IOLBF, 0);
    memset(&sa, 0, sizeof sa);
    sa.sa_handler = on_term;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    if (!app.headless) {
        SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1"); /* we handle SIGTERM ourselves */
        SDL_SetAppMetadata("CHIP-8", "1.0.0", "org.example.Chip8");
        if (!SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMEPAD | SDL_INIT_AUDIO)) {
            fprintf(stderr, "chip8: SDL_Init failed: %s\n", SDL_GetError());
            return 1;
        }
        if (!SDL_CreateWindowAndRenderer("CHIP-8", 1920, 1080, app.windowed ? SDL_WINDOW_RESIZABLE : SDL_WINDOW_FULLSCREEN,
                                         &app.window, &app.renderer)) {
            fprintf(stderr, "chip8: no window: %s\n", SDL_GetError());
            return 1;
        }
        /* Draw for 1920x1080; SDL scales to 720p, 1080p or 4K and keeps the proportions. */
        SDL_SetRenderLogicalPresentation(app.renderer, 1920, 1080, SDL_LOGICAL_PRESENTATION_LETTERBOX);
        SDL_SetRenderVSync(app.renderer, 1);
        SDL_HideCursor();
        open_audio(&app);
    }

    if (rom_path) {
        /* No bus: the console already opened the ROM and named it in ${rom}. SIGTERM still saves. */
    } else if (sd_bus_open_system(&app.bus) < 0) {
        app.bus = NULL;
        printf("no system bus: running without lifecycle events\n");
    } else if (!lifecycle_register(app.bus)) {
        /* The bus stays: the door may work without lifecycle events. */
    }

    if (!rom_path && get_rom(&app, mode, rom, message, sizeof message) != 0) {
        show_message(&app, message);
        goto out;
    }
    printf("ROM %s: %zu bytes\n", rom->id, rom->len);
    chip8_reset(m, app.headless ? 1u : (uint32_t)time(NULL) ^ (uint32_t)getpid());
    if (chip8_load(m, rom->bytes, rom->len) != 0) { /* load_rom's size check keeps this from happening */
        show_message(&app, "That game is not a CHIP-8 program.");
        goto out;
    }

    from = open_states(rom, m, &saves);
    if (from >= 0)
        from = load_state(saves, m);
    if (from == 0)
        printf("save: restored %s\n", STATE_SLOT);
    else if (from == 1)
        printf("save: %s is damaged, restored the one before it\n", STATE_SLOT);
    else if (from == -ENOENT)
        printf("save: none, a new game (%s)\n", strerror(-from));
    else
        printf("save: not loaded, a new game (%s)\n", strerror(-from));
    may_save = from >= 0 || from == -ENOENT || ask_replace(&app, saves, from);

    if (app.headless) {
        run_headless(&app, m, frames);
    } else if (run_window(&app, m) != 0) {
        goto out; /* the ROM stopped itself: nothing worth saving */
    }
    if (may_save) {
        printf("%s, saving\n", g_stopping ? "Stopping" : g_terminate ? "SIGTERM" : "done");
        save_state(saves, rom, m, g_stopping ? "stopping" : g_terminate ? "sigterm" : "quit");
    } else {
        printf("not saved: %s could not be loaded and is kept\n", STATE_SLOT);
    }
    if (app.bus && g_stopping) {
        lifecycle_save_done(app.bus);
        answered = 1;
    }
out:
    /* A Stopping that found nothing to save (no ROM yet) is answered all the same. */
    if (app.bus && g_stopping && !answered)
        lifecycle_save_done(app.bus);
    ruya_saves_close(saves);
    sd_bus_flush_close_unref(app.bus);
    if (!app.headless) {
        if (app.pad)
            SDL_CloseGamepad(app.pad);
        if (app.audio)
            SDL_DestroyAudioStream(app.audio);
        SDL_DestroyRenderer(app.renderer);
        SDL_DestroyWindow(app.window);
        SDL_Quit();
    }
    free(rom);
    free(m);
    return 0;
}
