/* SPDX-License-Identifier: CC0-1.0 */
/*
 * "Save now", "you were paused" and "you are back", for a game on RuyaOS. Copy ruya-lifecycle.{c,h} and
 * ruya-bus.{c,h} into your game, or link libruya. The guide is docs/developers/fullscreen-and-lifecycle.md.
 *
 *     static ruya_lifecycle life;                        (all zero; keep it as long as your game runs)
 *
 *     ruya_lifecycle_catch_sigterm();                    (once, at the start, before SDL_Init)
 *
 *     if (ruya_lifecycle_update(&life) > 0) {            (once per frame, also while you load)
 *         if (life.stopping) {
 *             if (loaded)
 *                 save_everything();
 *             ruya_lifecycle_saved();
 *             quit = 1;
 *         } else if (life.resumes != seen) {
 *             seen = life.resumes;
 *             open_pause_menu();
 *         }
 *     }
 *
 * Stopped before your save was loaded? Write nothing: call ruya_lifecycle_saved and quit. `seen` is a uint32_t, 0 at first.
 *
 * examples/lifecycle.c is this as a whole program. A crash, Force quit and a power cut give no notice: also save
 * when something important happens.
 *
 * Off the console, on one that cannot say these things and while the player has turned them off, everything stays 0:
 * there is nothing to check. Only a SIGTERM still counts, if you asked for it. There is no notice before a pause.
 *
 * Waiting: only ruya_lifecycle_saved waits. The library talks to the console in a thread of its own, from the first
 * call until your program ends; it never calls you. A plugin that carries this library stays in memory after its
 * dlclose, because of that thread.
 * Threads: any thread may call, each with a ruya_lifecycle of its own.
 * On RuyaOS a Flatpak needs --system-talk-name=org.ruyaos.Platform1, a .play permissions.platform: ["lifecycle"].
 * RUYA_DEBUG=1 in the environment prints each call to the console, its answer and each signal to stderr.
 *
 * Experimental: names may change; your game carries it, RuyaOS does not provide it.
 * SDK version: 0.1.0
 */
#ifndef RUYA_LIFECYCLE_H
#define RUYA_LIFECYCLE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int stopping;     /* 1: the console closes your game. Save now, call ruya_lifecycle_saved, quit. It never goes back to 0 */
    int ms_left;      /* while stopping: the time you can count on, counting down to 0. The console keeps its own clock,
                       * and may end your game when it is over. A time in which your game was frozen hardly counts */
    int background;   /* 1: you run on behind Home. Draw less; sound may go on. 0 again when you are back, and also when
                       * the console restarted its service: then nobody can say, so run as usual */
    uint32_t resumes; /* how often you came back, from a pause or from behind Home. Compare it with the last value */
    int64_t paused_ms; /* how long that was, the last time. Your clocks ran on: check your connections */
    unsigned char reserved[40]; /* 0, for later versions. Do nothing with it */
} ruya_lifecycle;

/* Call it once per frame. 1: something other than `ms_left` is new. 0: nothing is. Negative, and `lifecycle` keeps
 * what it had:
 *   -ECHILD  in a child process after fork() without exec
 *   -EINVAL  `lifecycle` is NULL */
int ruya_lifecycle_update(ruya_lifecycle *lifecycle);

/* Everything is on the disk: the console stops waiting and ends your game, so write nothing after it. Call it after
 * your last write, also when that failed; ruya_saves_write returns when the data is on the disk. If a thread of yours
 * writes, wait for that thread first. This call waits for the
 * console's answer, normally about a millisecond and never more than a second, so your program can end right after it.
 * Without a stop that an update has shown you, it does nothing and does not count for a later one; a second call does
 * nothing, and returns at once even while the first one still waits: end your program after the first.
 * 0, or -ECHILD as above. */
int ruya_lifecycle_saved(void);

/* From now on a SIGTERM counts as `stopping`, with 5000 in `ms_left`, and no longer ends your program: you must quit.
 * It is the second way in: for a console without these events, Steam and a PC, and it follows at the end of the
 * console's wait. One stop is one `stopping`, whichever comes first. Call it once at the start; a second call is
 * fine. 0, also on Windows, which has no such signal. Negative, and nothing is changed:
 *   -EBUSY   your program already has a handler for SIGTERM, or ignores it. SDL_Init installs one: make this call
 *            before it. From a handler of your own call ruya_lifecycle_sigterm
 *   -ECHILD  as above
 *   another  the library's thread could not start (no memory, too many open files)
 * A child that you fork without exec still ends on a SIGTERM. */
int ruya_lifecycle_catch_sigterm(void);

/* For a program with a SIGTERM handler of its own: call this from it, instead of ruya_lifecycle_catch_sigterm. It only
 * notes the signal, for the next update. Allowed in a signal handler. When SDL_Init came first, SDL has the signal and
 * gives you an SDL_EVENT_QUIT, which does not say whether it was the signal, a closed window or Ctrl+C: call this on it
 * only if your game saves and quits on every one of them. */
void ruya_lifecycle_sigterm(void);

#ifdef __cplusplus
}
#endif

#endif
