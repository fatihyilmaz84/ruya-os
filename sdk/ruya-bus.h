/* SPDX-License-Identifier: CC0-1.0 */
/*
 * ruya-bus: the console's door for the other parts of this library. INTERNAL: a game never includes it and
 * libruya does not export it; it may change at any time. Linux only.
 *
 * One connection to the system bus and one thread, both from the first step until the process ends.
 * libsystemd is loaded at run time, so nothing here needs its headers and a PC without it still starts the
 * game. Only the thread touches the connection. "On the thread" below: call it from a step, a timer, a
 * signal or an answer, never from a function the game calls.
 *
 * Time here is the time this process ran: while the console holds it frozen (another player, a pause) no
 * deadline comes nearer by more than 1.5 seconds, and after it wakes up the answers that came meanwhile are read before any timer runs.
 */
#ifndef RUYA_BUS_H
#define RUYA_BUS_H

#include <stdint.h>

#pragma GCC visibility push(hidden)

typedef struct sd_bus sd_bus;
typedef struct sd_bus_message sd_bus_message;
typedef struct sd_bus_slot sd_bus_slot;

/* What a part needs of libsystemd to fill in a call and read an answer (sd_bus_message_*). */
struct ruya_bus_sd {
    int (*message_append)(sd_bus_message *m, const char *types, ...);
    int (*message_open_container)(sd_bus_message *m, char type, const char *contents);
    int (*message_close_container)(sd_bus_message *m);
    int (*message_read)(sd_bus_message *m, const char *types, ...);
    int (*message_enter_container)(sd_bus_message *m, char type, const char *contents);
    int (*message_exit_container)(sd_bus_message *m);
    int (*message_skip)(sd_bus_message *m, const char *types);
    int (*message_at_end)(sd_bus_message *m, int complete);
};
extern struct ruya_bus_sd ruya_sd;

/* ---- From any thread. */

/* Runs fn(arg) on the thread, in the order posted; starts the thread if there is none. `step` is the
 * caller's until fn is called. 0, or a negative errno when the thread cannot start: fn is never called then. */
typedef struct ruya_bus_step {
    void (*fn)(void *arg);
    void *arg;
    struct ruya_bus_step *next;
} ruya_bus_step;
int ruya_bus_post(ruya_bus_step *step, void (*fn)(void *arg), void *arg);

/* A part's beginning, all zero at first: fn(NULL) on the thread, once, from the first call that can start the thread.
 * After one that cannot, the next try is a second later. 0 when it is posted, now or before; else a negative errno. */
typedef struct ruya_bus_beginning {
    int begun;
    int64_t at;
    ruya_bus_step step;
} ruya_bus_beginning;
int ruya_bus_begin(ruya_bus_beginning *beginning, void (*fn)(void *arg));

/* The one lock of what a part shows the game. The thread holds it for a few assignments, never across a call
 * to the console or a file. */
void ruya_bus_lock(void);
void ruya_bus_unlock(void);
/* Wakes every ruya_bus_wait. */
void ruya_bus_changed(void);
/* With the lock held: waits for ruya_bus_changed, until `until` of ruya_bus_clock (-1: no limit). 0 when that time came. */
int ruya_bus_wait(int64_t until);
int64_t ruya_bus_clock(void); /* milliseconds, the frozen time included */
/* 1 in a child process of the one that has the thread: nothing here works there, and the lock may be held for ever. */
int ruya_bus_forked(void);

/* ---- On the thread. */

/* -ENOSYS, in every part: no console for this program, or one without the interface that was asked. It ends a call at
 * once, and holds for no longer than that call: the service may still be starting. */

/* The answer of the console for each status word: 0 for "ok", else the errno (ruya-roms.h has the table). */
int ruya_bus_status(const char *status);

/*
 * One call of org.ruyaos.Platform1 at a time. The caller sets the first fields and calls ruya_bus_ask;
 * `answered` comes once, never from inside ruya_bus_ask. `err` 0: the status was "ok" and `m` stands behind
 * it, valid until `answered` returns. "busy" and "rate-limited" are asked again inside, for at most 15 seconds.
 */
typedef struct ruya_bus_call {
    const char *interface, *member;
    int (*fill)(sd_bus_message *m, void *arg); /* appends the arguments; NULL for none. Negative: an errno */
    void (*answered)(void *arg, int err, sd_bus_message *m);
    void *arg;
    int fds;  /* the answer brings fds: with too many of them the answer is -EMFILE */
    int urgent; /* it does not wait for this library's pace: for SaveDone, once per stop */
    int once; /* "busy" is the answer from now on: nobody waits for this call any more */
    /* The bus's own. */
    int state, tries;
    int losses; /* connections that ended before its answer */
    int alone;  /* no other answer with fds beside it, so that it is known which one had too many */
    int64_t at, busy_since;
    sd_bus_slot *slot;
    struct ruya_bus_call *next;
} ruya_bus_call;
void ruya_bus_ask(ruya_bus_call *call);
/* `answered` will not come. The console may have carried the call out. Nothing for a call that is not on its way. */
void ruya_bus_drop(ruya_bus_call *call);
/* 1 from ruya_bus_ask until `answered` or a drop; ruya_bus_sent: 1 while its answer is awaited. */
int ruya_bus_busy(const ruya_bus_call *call);
int ruya_bus_sent(const ruya_bus_call *call);

/* Milliseconds that this process ran: what every deadline counts, also those of ruya_bus_later. */
int64_t ruya_bus_ran(void);

/* fn(arg) once, after `ms`. Setting it again replaces it. */
typedef struct ruya_bus_timer {
    void (*fn)(void *arg);
    void *arg;
    int64_t at;
    int on;
    struct ruya_bus_timer *next;
} ruya_bus_timer;
void ruya_bus_later(ruya_bus_timer *timer, int64_t ms, void (*fn)(void *arg), void *arg);
void ruya_bus_never(ruya_bus_timer *timer);

/* Asking again after an error, all zero at first: a second later, then twice as long each time, at most 30 s. An answer
 * that says that there is no console for this program (-ENOSYS, -EPERM) ends it, until another service comes (`left`,
 * `came`); but not after a call that worked: then the service is only not ready yet. */
typedef struct ruya_bus_retry {
    int worked;
    int64_t ms;
} ruya_bus_retry;
void ruya_bus_worked(ruya_bus_retry *retry);
void ruya_bus_retry_soon(ruya_bus_retry *retry); /* another service: from a second again */
/* After the error `err`: fn(NULL) on `timer`, and 1. Or nothing on `timer`, and 0: it is over. */
int ruya_bus_retry_later(ruya_bus_retry *retry, int err, ruya_bus_timer *timer, void (*fn)(void *arg));

/* The signals of one interface, from the console's service and nobody else. Joining twice is fine.
 * left: the service went away or restarted, and has forgotten everything: drop or ask again what is on its way. A
 *   call still sent after it is answered with -EIO.
 * listens: the part waits for signals also when it has no call and no timer, so a lost connection is made anew at once.
 * came: the service is there, after a time in which this library knew that it was not. May be NULL.
 * lost: only our connection was lost, and there is a new one. The service still knows what this app began, and what
 *   it said meanwhile did not reach us. Calls whose answers were lost are on their way again already; drop those
 *   that must not be made twice. */
typedef struct ruya_bus_part {
    const char *interface;
    void (*signal)(const char *member, sd_bus_message *m);
    void (*left)(void);
    void (*lost)(void);
    void (*came)(void);
    int listens;
    int joined;
    struct ruya_bus_part *next;
} ruya_bus_part;
void ruya_bus_join(ruya_bus_part *part);

/* One line on stderr when RUYA_DEBUG is 1. */
void ruya_bus_say(const char *format, ...) __attribute__((format(printf, 1, 2)));

#pragma GCC visibility pop

#endif
