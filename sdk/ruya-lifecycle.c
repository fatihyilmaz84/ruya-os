/* SPDX-License-Identifier: CC0-1.0 */
/* ruya-lifecycle: see ruya-lifecycle.h. On Linux it registers with org.ruyaos.Platform1.Lifecycle through ruya-bus;
 * elsewhere nothing ever happens. */
#ifdef __linux__
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#endif
#include "ruya-lifecycle.h"

#include <errno.h>

#ifdef __linux__
#include "ruya-bus.h"

#include <signal.h>
#include <stdatomic.h>
#include <string.h>

#define INTERFACE "org.ruyaos.Platform1.Lifecycle"
#define SIGTERM_MS 5000     /* the console offers the player Force quit after 5 s: more is no promise */
#define LONGEST_MS 60000    /* the most the contract allows for a Stopping */
#define COUNT_MS 100        /* how often ms_left is counted down */
#define TELL_MS 1000        /* the longest ruya_lifecycle_saved waits */
#define FIRST_RETRY_MS 1000 /* after an error; then twice as long each time */
#define LAST_RETRY_MS 30000

static atomic_int sigterm; /* it came */

/* Under the bus's lock. */
static ruya_lifecycle shown;
static int told;     /* an update gave `stopping` to the game */
static int saved;    /* and the game said that it has saved */
static int counting; /* the thread counts ms_left down, or was told to */
static enum { NOBODY_WAITS, CONSOLE_WAITS, ANSWERING } save_wait; /* since a Stopping, for the SaveDone */

/* The thread's own. */
static ruya_bus_call registering, answering;
static ruya_bus_timer retry, count;
static int registered; /* it worked once */
static int64_t retry_ms = FIRST_RETRY_MS;
static int64_t stop_at; /* on ruya_bus_ran's clock */

/* ---- The end of the game. */

static void count_down(void *unused)
{
    const int64_t left = stop_at - ruya_bus_ran();
    (void)unused;
    ruya_bus_lock();
    shown.ms_left = left > 0 ? (int)left : 0;
    ruya_bus_unlock();
    if (left > 0)
        ruya_bus_later(&count, left < COUNT_MS ? left : COUNT_MS, count_down, NULL);
}

static void on_sigterm_shown(void *unused)
{
    stop_at = ruya_bus_ran() + SIGTERM_MS;
    count_down(unused);
}

static void on_answered(void *unused, int err, sd_bus_message *m)
{
    (void)unused, (void)err, (void)m; /* whatever it says, there is nothing more to do */
    ruya_bus_lock();
    save_wait = NOBODY_WAITS;
    ruya_bus_changed();
    ruya_bus_unlock();
}

/* save_wait is ANSWERING, unless the service left meanwhile. */
static void tell_saved(void *unused)
{
    int wanted;
    (void)unused;
    ruya_bus_lock();
    wanted = save_wait == ANSWERING;
    ruya_bus_unlock();
    if (!wanted)
        return;
    ruya_bus_drop(&answering);
    answering = (ruya_bus_call){
        .interface = INTERFACE, .member = "SaveDone", .answered = on_answered, .urgent = 1};
    ruya_bus_ask(&answering);
}

/* The console gives us `ms`. A second Stopping, or one after a SIGTERM, is the same stop: the time runs on, and a game
 * that has saved already is spoken for. */
static void on_stopping(uint32_t ms)
{
    int first, answer;
    ms = ms < LONGEST_MS ? ms : LONGEST_MS;
    ruya_bus_lock();
    first = !shown.stopping;
    shown.stopping = 1;
    if (first)
        shown.ms_left = (int)ms;
    answer = saved && save_wait != ANSWERING;
    if (save_wait != ANSWERING)
        save_wait = saved ? ANSWERING : CONSOLE_WAITS;
    counting |= first;
    ruya_bus_unlock();
    if (first) {
        stop_at = ruya_bus_ran() + ms;
        count_down(NULL);
    }
    if (answer)
        tell_saved(NULL);
}

/* ---- Registering: the console sends its signals to who asked for them. */

static void on_registered(void *unused, int err, sd_bus_message *m);

static void ask(void *unused)
{
    (void)unused;
    ruya_bus_never(&retry);
    ruya_bus_drop(&registering);
    registering = (ruya_bus_call){.interface = INTERFACE, .member = "Register", .answered = on_registered};
    ruya_bus_ask(&registering);
}

static void on_registered(void *unused, int err, sd_bus_message *m)
{
    (void)unused, (void)m;
    if (err == 0) {
        registered = 1;
        retry_ms = FIRST_RETRY_MS;
    } else if ((err == -ENOSYS || err == -EPERM) && !registered) {
        /* No console for this program, until another service comes: on_left, on_came. */
    } else { /* also not-allowed: the player can turn it on, or another player is signed in for now */
        ruya_bus_later(&retry, retry_ms, ask, NULL);
        retry_ms = retry_ms * 2 < LAST_RETRY_MS ? retry_ms * 2 : LAST_RETRY_MS;
    }
}

/* ---- What the bus tells us. */

static void on_signal(const char *member, sd_bus_message *m)
{
    uint64_t frozen_ms = 0;
    uint32_t deadline_ms = 0;
    if (strcmp(member, "Stopping") == 0 && ruya_sd.message_read(m, "u", &deadline_ms) > 0) {
        on_stopping(deadline_ms);
    } else if (strcmp(member, "Resume") == 0 && ruya_sd.message_read(m, "t", &frozen_ms) > 0) {
        ruya_bus_lock();
        shown.background = 0;
        shown.resumed++;
        shown.paused_ms = frozen_ms < INT64_MAX ? (int64_t)frozen_ms : INT64_MAX;
        ruya_bus_unlock();
    } else if (strcmp(member, "Background") == 0) {
        ruya_bus_lock();
        shown.background = 1;
        ruya_bus_unlock();
    }
}

/* A Resume may have been missed, and a game that runs as usual behind Home does less harm than one that stays quiet
 * in front. */
static void not_in_background(void)
{
    ruya_bus_lock();
    shown.background = 0;
    ruya_bus_unlock();
}

/* The next service knows neither us nor a Stopping of this one. */
static void on_left(void)
{
    not_in_background();
    ruya_bus_drop(&answering);
    on_answered(NULL, 0, NULL);
    retry_ms = FIRST_RETRY_MS;
    ask(NULL);
}

/* To the service a new connection is a stranger. A call that was on its way is on its way again. */
static void on_lost(void)
{
    not_in_background();
    if (!ruya_bus_busy(&registering))
        ask(NULL);
}

/* It may be the first one, or another than the one that did not know these events. */
static void on_came(void)
{
    if (!ruya_bus_busy(&registering))
        ask(NULL);
}

static ruya_bus_part part = {
    .interface = INTERFACE, .signal = on_signal, .left = on_left, .lost = on_lost, .came = on_came, .listens = 1};

static void begin(void *unused)
{
    ruya_bus_join(&part); /* the match first: no signal after the Register is missed */
    ask(unused);
}

static ruya_bus_beginning beginning;

/* ---- The game's threads. */

int ruya_lifecycle_update(ruya_lifecycle *lifecycle)
{
    static ruya_bus_step step;
    int news, count_now;
    if (!lifecycle)
        return -EINVAL;
    if (ruya_bus_forked()) /* the lock may be held for ever */
        return -ECHILD;
    ruya_bus_begin(&beginning, begin);
    ruya_bus_lock();
    if (atomic_load(&sigterm) && !shown.stopping) {
        shown.stopping = 1;
        shown.ms_left = SIGTERM_MS;
    }
    count_now = shown.stopping && !counting;
    counting |= count_now;
    news = lifecycle->stopping != shown.stopping || lifecycle->background != shown.background ||
           lifecycle->resumed != shown.resumed;
    *lifecycle = shown;
    told |= shown.stopping;
    ruya_bus_unlock();
    if (count_now && ruya_bus_post(&step, on_sigterm_shown, NULL) < 0) { /* no thread: the next frame tries again */
        ruya_bus_lock();
        counting = 0;
        ruya_bus_unlock();
    }
    return news;
}

int ruya_lifecycle_saved(void)
{
    static ruya_bus_step step;
    int64_t until;
    int answer;
    if (ruya_bus_forked())
        return -ECHILD;
    ruya_bus_lock();
    answer = told && !saved && save_wait == CONSOLE_WAITS;
    saved |= told;
    if (answer)
        save_wait = ANSWERING;
    ruya_bus_unlock();
    if (!answer)
        return 0;
    ruya_bus_post(&step, tell_saved, NULL); /* the thread runs: the Stopping came through it */
    until = ruya_bus_clock() + TELL_MS;
    ruya_bus_lock();
    while (save_wait == ANSWERING && ruya_bus_wait(until))
        ;
    ruya_bus_unlock();
    return 0;
}

void ruya_lifecycle_sigterm(void)
{
    atomic_store(&sigterm, 1);
}

static void on_sigterm(int unused)
{
    (void)unused;
    ruya_lifecycle_sigterm();
}

int ruya_lifecycle_catch_sigterm(void)
{
    struct sigaction before, ours = {.sa_handler = on_sigterm, .sa_flags = SA_RESTART};
    int r;
    if (ruya_bus_forked())
        return -ECHILD;
    r = ruya_bus_begin(&beginning, begin); /* the thread also keeps the handler's code in memory */
    if (r < 0)
        return r;
    sigaction(SIGTERM, NULL, &before);
    if (before.sa_handler == on_sigterm)
        return 0;
    if (before.sa_handler != SIG_DFL)
        return -EBUSY;
    sigemptyset(&ours.sa_mask);
    sigaction(SIGTERM, &ours, NULL);
    return 0;
}
#else
int ruya_lifecycle_update(ruya_lifecycle *lifecycle)
{
    return lifecycle ? 0 : -EINVAL;
}

int ruya_lifecycle_saved(void)
{
    return 0;
}

void ruya_lifecycle_sigterm(void)
{
}

int ruya_lifecycle_catch_sigterm(void)
{
    return 0;
}
#endif
