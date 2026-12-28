/* SPDX-License-Identifier: CC0-1.0 */
/*
 * Plays the whole program of a sample, without a screen, up to its question about a save that could not
 * be loaded, and answers it with a (virtual) controller or with keys. The sample's test includes its
 * main.c with `main` renamed, then this file, and calls drive_question(). The linker puts the
 * functions below in the place of SDL's (WRAPPED in the Makefile): SDL_Delay, which every loop of the
 * samples calls, is where the script goes on.
 *
 * With QUESTION_SHOTS=<folder> it saves a picture of the question for the controller and the keys.
 */
#include <dirent.h>
#include <errno.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>

#include "ruya-saves.h"

int __real_open(const char *, int, ...);
void __real_SDL_Delay(Uint32);
bool __real_SDL_PollEvent(SDL_Event *);
bool __real_SDL_HideCursor(void);
bool __real_SDL_CreateWindowAndRenderer(const char *, int, int, SDL_WindowFlags, SDL_Window **, SDL_Renderer **);
bool __real_SDL_RenderDebugText(SDL_Renderer *, float, float, const char *);
bool __real_SDL_RenderPresent(SDL_Renderer *);

struct sample {
    const char *name;
    int (*main)(int, char **);
    char **argv;
    ruya_save_kind kind;
    const char *game, *slot;
    const char *const *accepts; /* what the sample loads */
    int asks_again; /* after "keep", its save button asks once more */
};

/* What is there before the program asks: a controller, a button, stick or key that is held, a slot of a
 * newer version of the format, a data folder that cannot be opened, a slow first frame. */
enum { PAD = 1, HOLD_A = 2, HOLD_ENTER = 4, HOLD_STICK = 8, NEWER = 16, NO_OPEN = 32, NO_ACCESS = 64, SLOW_FRAME = 128 };
enum act { WAIT, SEES, SEES_NOT, SAME, PRESS, RELEASE, TAP, STICK, SLOW, OPENS, KEY, REPEAT, PLUG, SHOT, TERM, QUIT, END };

struct step {
    enum act act;
    int value; /* milliseconds, a button, the left stick up and down, or a key */
    const char *text;
};

static struct {
    const struct sample *sample;
    const struct step *step;
    int setup;
    int slow;       /* the next frame comes after the first moments of the question */
    int open_errno; /* not 0: the data folder cannot be opened */
    Uint64 wait_until;
    SDL_JoystickID pad;
    char now[2048], frame[2048]; /* the texts drawn so far, and those of the last whole picture */
    char before[4096];           /* the slot's files before the program started */
    char slot[4096];             /* the slot's folder */
    const char *shot;
} drive;

static void drive_fail(const char *why, const char *text)
{
    fprintf(stderr, "%s question: FAILED: step %d: %s %s\n--- on the screen:\n%s", drive.sample->name,
            drive.step ? (int)drive.step->act : -1, why, text ? text : "", drive.frame);
    exit(1);
}

/* The names and bytes of the slot's files. */
static void drive_files(char out[4096])
{
    struct dirent **list;
    int n = scandir(drive.slot, &list, NULL, alphasort);
    size_t len = 0;
    memset(out, 0, 4096);
    for (int i = 0; i < n; i++) {
        char path[4400];
        FILE *f;
        if (list[i]->d_name[0] != '.') {
            snprintf(path, sizeof path, "%s/%s", drive.slot, list[i]->d_name);
            len += (size_t)snprintf(out + len, 4096 - len, "[%s]", list[i]->d_name);
            f = fopen(path, "rb");
            if (f) {
                len += fread(out + len, 1, 4095 - len, f);
                fclose(f);
            }
        }
        free(list[i]);
    }
    if (n >= 0)
        free(list);
}

static int drive_same(void)
{
    char files[4096];
    drive_files(files);
    return memcmp(files, drive.before, sizeof files) == 0;
}

static void drive_key(SDL_Keycode key, bool repeat)
{
    SDL_Event e;
    SDL_zero(e);
    e.type = SDL_EVENT_KEY_DOWN;
    e.key.key = key;
    e.key.down = true;
    e.key.repeat = repeat;
    SDL_PushEvent(&e);
}

static void drive_pad(int button, bool down)
{
    /* Not left open: the program is the first to open it for good, as with a real one. */
    SDL_Joystick *pad = SDL_OpenJoystick(drive.pad);
    if (!SDL_SetJoystickVirtualButton(pad, button, down))
        drive_fail("the virtual controller:", SDL_GetError());
    SDL_CloseJoystick(pad);
}

static void drive_stick(int value)
{
    SDL_Joystick *pad = SDL_OpenJoystick(drive.pad);
    if (!SDL_SetJoystickVirtualAxis(pad, SDL_GAMEPAD_AXIS_LEFTY, (Sint16)value))
        drive_fail("the virtual controller:", SDL_GetError());
    SDL_CloseJoystick(pad);
}

int __wrap_open(const char *path, int flags, ...)
{
    if (!drive.open_errno || strcmp(path, getenv("XDG_DATA_HOME")) != 0)
        return __real_open(path, flags);
    errno = drive.open_errno;
    return -1;
}

static void drive_plug(void)
{
    SDL_VirtualJoystickDesc desc;
    SDL_INIT_INTERFACE(&desc);
    desc.type = SDL_JOYSTICK_TYPE_GAMEPAD;
    desc.naxes = SDL_GAMEPAD_AXIS_COUNT;
    desc.nbuttons = SDL_GAMEPAD_BUTTON_COUNT;
    drive.pad = SDL_AttachVirtualJoystick(&desc);
    if (!drive.pad)
        drive_fail("no virtual controller:", SDL_GetError());
}

/* The script goes on until it waits. */
void __wrap_SDL_Delay(Uint32 ms)
{
    static int waited; /* pictures drawn while a step waits for a text */
    SDL_Event e;
    while (SDL_GetTicks() >= drive.wait_until) {
        const struct step *s = drive.step;
        switch (s->act) {
        case WAIT:
            drive.wait_until = SDL_GetTicks() + (Uint64)s->value;
            break;
        case SEES:
            if (!strstr(drive.frame, s->text)) {
                if (++waited > 2000)
                    drive_fail("the screen does not say", s->text);
                usleep(2000);
                return;
            }
            waited = 0;
            break;
        case SEES_NOT:
            if (strstr(drive.frame, s->text))
                drive_fail("the screen says", s->text);
            break;
        case SAME:
            if (!drive_same())
                drive_fail("the slot was written", NULL);
            break;
        case PRESS:
        case RELEASE:
            drive_pad(s->value, s->act == PRESS);
            break;
        case TAP: /* a press of 50 ms */
            if (!waited) {
                drive_pad(s->value, true);
                drive.wait_until = SDL_GetTicks() + 50;
                waited = 1;
                continue;
            }
            waited = 0;
            drive_pad(s->value, false);
            drive.wait_until = SDL_GetTicks() + 50;
            break;
        case STICK:
            drive_stick(s->value);
            drive.wait_until = SDL_GetTicks() + 50;
            break;
        case SLOW:
            drive.slow = 1;
            break;
        case OPENS: /* the data folder can be opened again */
            drive.open_errno = 0;
            break;
        case KEY:
        case REPEAT:
            drive_key((SDL_Keycode)s->value, s->act == REPEAT);
            drive.wait_until = SDL_GetTicks() + 50;
            break;
        case PLUG: /* a controller appears */
            drive_plug();
            break;
        case SHOT:
            drive.shot = s->text;
            break;
        case TERM:
            raise(SIGTERM);
            break;
        case QUIT:
            SDL_zero(e);
            e.type = SDL_EVENT_QUIT;
            SDL_PushEvent(&e);
            break;
        case END:
            drive.wait_until = SDL_GetTicks() + 5000;
            drive.step--; /* it must have left by then */
            if (++waited > 1)
                drive_fail("the program goes on", NULL);
            break;
        }
        drive.step++;
        if (s->act == SHOT || s->act == TERM || s->act == QUIT)
            break;
    }
    __real_SDL_Delay(ms > 2 ? 2 : ms);
}

/* The events are handled; what follows in the samples is the frame. */
bool __wrap_SDL_PollEvent(SDL_Event *e)
{
    bool any = __real_SDL_PollEvent(e);
    if (!any && drive.slow) {
        drive.slow = 0;
        __real_SDL_Delay(ASK_DEAF_MS + 100);
    }
    return any;
}

/* Both samples call it once their window is there and before they load. */
bool __wrap_SDL_HideCursor(void)
{
    if (drive.setup & PAD)
        drive_plug();
    if (drive.setup & HOLD_A)
        drive_pad(SDL_GAMEPAD_BUTTON_SOUTH, true);
    if (drive.setup & HOLD_STICK)
        drive_stick(30000);
    if (drive.setup & HOLD_ENTER)
        drive_key(SDLK_RETURN, false);
    return __real_SDL_HideCursor();
}

bool __wrap_SDL_CreateWindowAndRenderer(const char *title, int w, int h, SDL_WindowFlags flags, SDL_Window **window,
                                        SDL_Renderer **renderer)
{
    (void)w, (void)h;
    return __real_SDL_CreateWindowAndRenderer(title, 1280, 720, flags & ~SDL_WINDOW_FULLSCREEN, window, renderer);
}

bool __wrap_SDL_RenderDebugText(SDL_Renderer *renderer, float x, float y, const char *text)
{
    size_t len = strlen(drive.now);
    float sx, sy;
    SDL_GetRenderScale(renderer, &sx, &sy);
    /* Inside the safe area of 1920 x 1080: 5 % at each edge. */
    if (x * sx < 96 || (x + 8 * (float)strlen(text)) * sx > 1920 - 96 || y * sy < 54 || (y + 8) * sy > 1080 - 54)
        drive_fail("outside the safe area:", text);
    snprintf(drive.now + len, sizeof drive.now - len, "%s\n", text);
    return __real_SDL_RenderDebugText(renderer, x, y, text);
}

bool __wrap_SDL_RenderPresent(SDL_Renderer *renderer)
{
    const char *folder = getenv("QUESTION_SHOTS");
    if (drive.shot && folder) {
        char path[4096];
        SDL_Surface *picture = SDL_RenderReadPixels(renderer, NULL);
        snprintf(path, sizeof path, "%s/%s-%s.png", folder, drive.sample->name, drive.shot);
        if (!picture || picture->w != 1280 || !SDL_SavePNG(picture, path))
            drive_fail("no picture:", SDL_GetError());
        SDL_DestroySurface(picture);
    }
    drive.shot = NULL;
    memcpy(drive.frame, drive.now, sizeof drive.frame);
    drive.now[0] = '\0';
    return __real_SDL_RenderPresent(renderer);
}

/* Runs the program once with this script, in a process of its own. */
static void drive_run(const char *what, int setup, const struct step *steps)
{
    int status;
    pid_t pid = fork();
    if (pid == 0) {
        int argc = 0;
        while (drive.sample->argv[argc])
            argc++;
        drive.setup = setup;
        drive.slow = (setup & SLOW_FRAME) != 0;
        drive.open_errno = setup & NO_OPEN ? EIO : setup & NO_ACCESS ? EACCES : 0;
        drive.step = steps;
        exit(drive.sample->main(argc, drive.sample->argv));
    }
    if (pid < 0 || waitpid(pid, &status, 0) != pid || !WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        fprintf(stderr, "%s question: FAILED: %s\n", drive.sample->name, what);
        exit(1);
    }
}

/* The slot holds a save of a build this one is not, or one of a newer version of the format, and the
 * scripts compare with that. */
static void drive_unloadable(int newer)
{
    ruya_save_info info = {.kind = drive.sample->kind, .slot = drive.sample->slot, .compat = "another-build"};
    ruya_saves *s;
    if (ruya_saves_open(drive.sample->game, NULL, &s) != 0)
        drive_fail("cannot open the saves", NULL);
    ruya_saves_remove(s, info.kind, info.slot); /* none the first time */
    if (ruya_saves_write(s, &info, "older", 5) != 0 ||
        ruya_saves_write(s, &info, "precious", 8) != 0)
        drive_fail("cannot make the save", NULL);
    ruya_saves_close(s);
    if (newer) {
        char path[4200];
        FILE *f;
        snprintf(path, sizeof path, "%s/slot.json", drive.slot);
        f = fopen(path, "w");
        if (!f || fputs("{\"format\": 2, \"parts\": [\"data-2\"]}", f) < 0 || fclose(f) != 0)
            drive_fail("cannot make the newer save", NULL);
    }
    drive_files(drive.before);
    if (!strstr(drive.before, "[slot.json]"))
        drive_fail("the slot is not in", drive.slot); /* else nothing would be compared */
}

static void drive_expect(const char *what, int replaced)
{
    const ruya_saves_options options = {.accepts = drive.sample->accepts};
    ruya_saves *s;
    void *data;
    size_t len;
    int r;
    if (ruya_saves_open(drive.sample->game, &options, &s) != 0)
        drive_fail("cannot open the saves", NULL);
    r = ruya_saves_read(s, drive.sample->kind, drive.sample->slot, &data, &len);
    free(data);
    ruya_saves_close(s);
    if (replaced ? r != 0 : r != -ENOTSUP || !drive_same())
        drive_fail(replaced ? "it was not replaced:" : "it was not kept:", what);
}

#define A SDL_GAMEPAD_BUTTON_SOUTH
#define B SDL_GAMEPAD_BUTTON_EAST
#define UP SDL_GAMEPAD_BUTTON_DPAD_UP
#define DOWN SDL_GAMEPAD_BUTTON_DPAD_DOWN
#define ON_KEEP {SEES, 0, "> Keep it and play without saving"}
#define ON_REPLACE {SEES, 0, "> Start again and replace it for good"}
#define ASKED {SEES, 0, "could not be loaded."}, ON_KEEP, {SAME, 0, NULL}
#define READY {WAIT, ASK_DEAF_MS + 100, NULL}
#define GONE {WAIT, 300, NULL}, {SEES_NOT, 0, "could not be loaded.\n"}
#define STOP {TERM, 0, NULL}, {END, 0, NULL}
#define CLOSE {QUIT, 0, NULL}, {END, 0, NULL}
#define PICTURE(name) {SHOT, 0, name}, {WAIT, 100, NULL}

static void drive_question(const struct sample *sample, const char *data_home)
{
    static const struct step stopped[] = {ASKED, READY, {SAME, 0, NULL}, STOP};
    static const struct step closed[] = {ASKED, READY, CLOSE};
    /* A press by reflex is on "keep". */
    static const struct step a[] = {ASKED, {SEES, 0, "A: choose   B: keep it"}, READY, PICTURE("controller"), {TAP, A, NULL},
                                    GONE, {SAME, 0, NULL}, STOP};
    static const struct step enter[] = {ASKED, {SEES, 0, "Enter: choose   Esc: keep it"}, READY, PICTURE("keys"),
                                        {KEY, SDLK_RETURN, NULL}, GONE, {SAME, 0, NULL}, CLOSE};
    static const struct step mash[] = {ASKED, {TAP, A, NULL}, {TAP, A, NULL}, {TAP, A, NULL}, {TAP, A, NULL}, {TAP, A, NULL},
                                       {TAP, A, NULL}, {TAP, A, NULL}, {TAP, A, NULL}, {TAP, A, NULL}, {TAP, A, NULL},
                                       {TAP, A, NULL}, {TAP, A, NULL}, {SAME, 0, NULL}, STOP};
    static const struct step b_then_stop[] = {ASKED, READY, {TAP, DOWN, NULL}, ON_REPLACE, {TAP, B, NULL}, GONE, {SAME, 0, NULL}, STOP};
    static const struct step b_then_close[] = {ASKED, READY, {TAP, B, NULL}, GONE, CLOSE};
    static const struct step esc[] = {ASKED, READY, {KEY, SDLK_DOWN, NULL}, ON_REPLACE, {KEY, SDLK_ESCAPE, NULL}, GONE,
                                      {SAME, 0, NULL}, STOP};
    static const struct step up_again[] = {ASKED, READY, {TAP, DOWN, NULL}, ON_REPLACE, {TAP, UP, NULL}, ON_KEEP,
                                           {KEY, SDLK_DOWN, NULL}, ON_REPLACE, {KEY, SDLK_UP, NULL}, ON_KEEP,
                                           {STICK, 30000, NULL}, ON_REPLACE, {STICK, 0, NULL}, {STICK, -30000, NULL}, ON_KEEP,
                                           {STICK, 0, NULL}, {TAP, A, NULL}, GONE, STOP};
    /* "Save now" asks again, and the focus is on "keep" again. */
    static const struct step again[] = {ASKED, READY, {TAP, DOWN, NULL}, ON_REPLACE, {TAP, B, NULL}, GONE, {TAP, A, NULL}, ASKED,
                                        {KEY, SDLK_RETURN, NULL}, READY, ASKED, {TAP, A, NULL}, GONE, {SAME, 0, NULL}, CLOSE};
    /* The player runs down and presses "save now": the stick is not for the question. */
    static const struct step running[] = {ASKED, READY, {TAP, A, NULL}, GONE, {STICK, 30000, NULL}, {TAP, A, NULL}, ASKED,
                                          READY, {STICK, 29000, NULL}, {WAIT, 100, NULL}, ON_KEEP, {TAP, A, NULL}, GONE, CLOSE};
    static const struct step down_a[] = {ASKED, READY, {TAP, DOWN, NULL}, ON_REPLACE, PICTURE("controller-replace"),
                                         {TAP, A, NULL}, GONE, STOP};
    static const struct step down_enter[] = {ASKED, READY, {KEY, SDLK_DOWN, NULL}, ON_REPLACE, {KEY, SDLK_RETURN, NULL}, GONE, CLOSE};
    static const struct step stick_a[] = {ASKED, READY, {STICK, 30000, NULL}, ON_REPLACE, {STICK, 0, NULL}, {TAP, A, NULL}, GONE, STOP};
    /* Held since before the question: no answer, however long; let go and pressed again it is one. */
    static const struct step held[] = {ASKED, {WAIT, 1000, NULL}, ASKED, {RELEASE, A, NULL}, {WAIT, 100, NULL}, ASKED,
                                       {TAP, DOWN, NULL}, {TAP, A, NULL}, GONE, STOP};
    static const struct step plugged[] = {ASKED, READY, {PLUG, 0, NULL}, {SEES, 0, "A: choose"}, {PRESS, A, NULL}, {WAIT, 600, NULL}, ASKED, STOP};
    /* The same, of a controller that says so only in its first report, a moment after it was opened. */
    static const struct step late[] = {ASKED, {PRESS, A, NULL}, {WAIT, 1000, NULL}, ASKED, {RELEASE, A, NULL},
                                       {WAIT, 100, NULL}, ASKED, {TAP, DOWN, NULL}, {TAP, A, NULL}, GONE, STOP};
    static const struct step held_stick[] = {ASKED, READY, {STICK, 29000, NULL}, {WAIT, 100, NULL}, ON_KEEP, {STICK, 0, NULL},
                                             {STICK, 30000, NULL}, ON_REPLACE, STOP};
    /* The same when the first frame comes late, and when the question that comes back does. */
    static const struct step slow_frame[] = {ASKED, {STICK, 29000, NULL}, {WAIT, 100, NULL}, ON_KEEP, {STICK, 0, NULL},
                                             {STICK, 30000, NULL}, ON_REPLACE, STOP};
    static const struct step slow_again[] = {ASKED, READY, {TAP, A, NULL}, GONE, {STICK, 30000, NULL}, {SLOW, 0, NULL},
                                             {TAP, A, NULL}, ASKED, {STICK, 29000, NULL}, {WAIT, 100, NULL}, ON_KEEP,
                                             {TAP, A, NULL}, GONE, CLOSE};
    static const struct step held_key[] = {ASKED, {REPEAT, SDLK_RETURN, NULL}, READY, {REPEAT, SDLK_RETURN, NULL},
                                           {REPEAT, SDLK_ESCAPE, NULL}, {REPEAT, SDLK_DOWN, NULL}, {WAIT, 100, NULL}, ASKED, STOP};
    static const struct step others[] = {ASKED, READY, {TAP, SDL_GAMEPAD_BUTTON_WEST, NULL},
                                         {TAP, SDL_GAMEPAD_BUTTON_NORTH, NULL}, {TAP, SDL_GAMEPAD_BUTTON_START, NULL},
                                         {TAP, SDL_GAMEPAD_BUTTON_DPAD_RIGHT, NULL}, {KEY, SDLK_SPACE, NULL},
                                         {KEY, SDLK_A, NULL}, {WAIT, 100, NULL}, ASKED, STOP};
    /* No write replaces a newer version of the format, so the question does not offer it. */
#define ONLY_KEEP ASKED, {SEES, 0, "A newer version of this game made it."}, {SEES_NOT, 0, "Start again"}, READY
    static const struct step newer_a[] = {ONLY_KEEP, PICTURE("controller-newer"), {TAP, DOWN, NULL}, ON_KEEP, {TAP, A, NULL},
                                          GONE, {SAME, 0, NULL}, STOP};
    static const struct step newer_enter[] = {ONLY_KEEP, {KEY, SDLK_DOWN, NULL}, ON_KEEP, {KEY, SDLK_RETURN, NULL}, GONE, CLOSE};
    /* The data folder cannot be opened when the program starts, and can when it saves by itself. */
#define UNREAD ASKED, {SEES, 0, "Reading it failed. It may still be good."}, {OPENS, 0, NULL}, READY
    static const struct step unread_stop[] = {UNREAD, STOP};
    static const struct step unread_a[] = {UNREAD, {TAP, A, NULL}, GONE, {SAME, 0, NULL}, CLOSE};
    static const struct step unread_replace[] = {UNREAD, {TAP, DOWN, NULL}, ON_REPLACE, {TAP, A, NULL}, GONE, STOP};
    static const struct {
        const char *what;
        int setup;
        const struct step *steps;
        int replaced;
        int again; /* only for a sample that asks again */
    } runs[] = {
        {"nobody answers and it is stopped", PAD, stopped, 0, 0},
        {"nobody answers and it is closed", 0, closed, 0, 0},
        {"A alone keeps it", PAD, a, 0, 0},
        {"Enter alone keeps it", 0, enter, 0, 0},
        {"A again and again", PAD, mash, 0, 0},
        {"B keeps it, then it is stopped", PAD, b_then_stop, 0, 0},
        {"B keeps it, then it is closed", PAD, b_then_close, 0, 0},
        {"Esc keeps it", 0, esc, 0, 0},
        {"down and up again", PAD, up_again, 0, 0},
        {"it asks again", PAD, again, 0, 1},
        {"it asks again with the stick held", PAD, running, 0, 1},
        {"Enter from before, or keys that repeat", HOLD_ENTER, held_key, 0, 0},
        {"a controller that appears with A held", 0, plugged, 0, 0},
        {"a stick held from before", PAD | HOLD_STICK, held_stick, 0, 0},
        {"a stick held from before, a late first frame", PAD | HOLD_STICK | SLOW_FRAME, slow_frame, 0, 0},
        {"it asks again with the stick held, a late first frame", PAD, slow_again, 0, 1},
        {"the other buttons and keys", PAD, others, 0, 0},
        {"D-pad down and A replace it", PAD, down_a, 1, 0},
        {"arrow down and Enter replace it", 0, down_enter, 1, 0},
        {"the stick and A replace it", PAD, stick_a, 1, 0},
        {"A held from before", PAD | HOLD_A, held, 1, 0},
        {"A held from before, said late", PAD, late, 1, 0},
        {"a newer format, A", PAD | NEWER, newer_a, 0, 0},
        {"a newer format, Enter", NEWER, newer_enter, 0, 0},
        {"EIO at the open, nobody answers", NO_OPEN, unread_stop, 0, 0},
        {"EIO at the open, A alone", PAD | NO_OPEN, unread_a, 0, 0},
        {"EACCES at the open, nobody answers", NO_ACCESS, unread_stop, 0, 0},
        {"EACCES at the open, A alone", PAD | NO_ACCESS, unread_a, 0, 0},
        {"EIO at the open, replaced", PAD | NO_OPEN, unread_replace, 1, 0},
    };
    drive.sample = sample;
    snprintf(drive.slot, sizeof drive.slot, "%s/%s/%s/%s", data_home, sample->kind == RUYA_STATE ? "states" : "saves",
             sample->game ? sample->game : "main", sample->slot);
    setenv("XDG_DATA_HOME", data_home, 1);
    setenv("SDL_VIDEODRIVER", "dummy", 1);
    setenv("SDL_AUDIODRIVER", "dummy", 1);
    setenv("SDL_RENDER_DRIVER", "software", 1);
    setenv("SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS", "1", 1); /* the dummy window may have no focus */
    for (size_t i = 0; i < sizeof runs / sizeof runs[0]; i++) {
        if (runs[i].again && !sample->asks_again)
            continue;
        drive_unloadable(runs[i].setup & NEWER);
        fflush(stdout);
        drive_run(runs[i].what, runs[i].setup, runs[i].steps);
        drive_expect(runs[i].what, runs[i].replaced);
    }
}
