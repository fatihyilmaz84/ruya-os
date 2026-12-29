/* SPDX-License-Identifier: CC0-1.0 */
/* ruya-bus: see ruya-bus.h. Linux only; elsewhere this file is empty. */
#ifdef __linux__
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "ruya-bus.h"

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <time.h>
#include <unistd.h>

#define SERVICE "org.ruyaos.Platform1"
#define SERVICE_PATH "/org/ruyaos/Platform1"
#define DBUS "org.freedesktop.DBus"

#define REPLY_MS 30000       /* the longest a call waits for its answer */
#define BUSY_MS 15000        /* the longest "busy" and "rate-limited" are asked again */
#define LOOK_MS 2000         /* how long to look for a service that was never there */
#define RETURN_MS 10000      /* and for one that was: it restarts */
#define LEAVING_MS 1000      /* a call lost its answer: the word that the service left comes just after */
/* A connection that ends before the bus answered anything, or that was lost: so many in a row, with a pause. */
#define MAX_CONNECTS 3
#define CONNECT_PAUSE_MS 250
#define BEGIN_PAUSE_MS 1000 /* before the thread is started again, when it could not start */
#define FIRST_RETRY_MS 1000 /* ruya_bus_retry_later */
#define LAST_RETRY_MS 30000
#define MAX_LOSSES 2 /* a call whose answer was lost with the connection is sent again so often */
/* The console takes 10 calls at once from a game, then 2 a second, and SaveDone is one of them. So this
 * library takes less: 6 at once, then one every 700 ms. What is left is for an urgent call, which SaveDone is. */
#define CALL_COSTS_MS 700
#define CREDIT_MS (6 * CALL_COSTS_MS)
/* While a deadline is set the thread looks at the clock at least this often, and of a look that came later only this
 * much more counts: the process did not run (time_passed). */
#define LOOK_EVERY_MS 1000
#define FROZEN_MS 500

struct ruya_bus_sd ruya_sd;

/* The rest of libsystemd, for this file. */
static struct {
    int (*open_system)(sd_bus **bus);
    sd_bus *(*close_unref)(sd_bus *bus);
    int (*process)(sd_bus *bus, sd_bus_message **m);
    int (*get_fd)(sd_bus *bus);
    int (*get_events)(sd_bus *bus);
    int (*get_timeout)(sd_bus *bus, uint64_t *usec);
    int (*call_async)(sd_bus *bus, sd_bus_slot **slot, sd_bus_message *m,
                      int (*fn)(sd_bus_message *m, void *arg, void *error), void *arg, uint64_t usec);
    int (*match_signal_async)(sd_bus *bus, sd_bus_slot **slot, const char *sender, const char *path,
                              const char *interface, const char *member,
                              int (*fn)(sd_bus_message *m, void *arg, void *error),
                              int (*installed)(sd_bus_message *m, void *arg, void *error), void *arg);
    int (*add_match_async)(sd_bus *bus, sd_bus_slot **slot, const char *match,
                           int (*fn)(sd_bus_message *m, void *arg, void *error),
                           int (*installed)(sd_bus_message *m, void *arg, void *error), void *arg);
    sd_bus_slot *(*slot_unref)(sd_bus_slot *slot);
    int (*new_method_call)(sd_bus *bus, sd_bus_message **m, const char *to, const char *path,
                           const char *interface, const char *member);
    sd_bus_message *(*message_unref)(sd_bus_message *m);
    const struct {
        const char *name, *message;
        int need_free;
    } *(*message_get_error)(sd_bus_message *m);
    const char *(*message_get_sender)(sd_bus_message *m);
    const char *(*message_get_member)(sd_bus_message *m);
} sd;

/* No time-out of sd-bus's own: it counts the time the process was frozen, and it runs before the messages. */
#define NO_TIMEOUT UINT64_MAX

/* ---- Between the threads. */

static pthread_once_t once = PTHREAD_ONCE_INIT;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed;
static atomic_int thread_pid; /* the process that has the thread; 0 before it starts */
static int wake = -1;         /* an eventfd */
static ruya_bus_step *steps, **steps_end = &steps;
static atomic_int debug;

/* ---- The thread's own. */

enum { IDLE, QUEUED, SENT, ANSWERED, PAUSED };
static sd_bus *bus;
static int connected_once, attempts;
static int64_t connect_at; /* not before */
static int unusable;       /* the bus does not say who owns the service's name, or a call found the connection dead */
static int strays;         /* an answer with fds may still come on this connection for a call that was dropped */
static int lost;           /* a connection that was ready ended, and no new one is */
static int ready;       /* who owns the service's name is known */
static char owner[256]; /* its unique name; "" when the service is not there */
static char owner_before[256]; /* the same, on the connection that was lost */
static int seen;        /* it was there */
static int64_t gone_at; /* since when it is not */
static ruya_bus_call *calls;
static ruya_bus_timer *timers;
static ruya_bus_part *parts;
static int64_t ran, looked; /* the time this process ran, and the clock when that was last known */
static int64_t credit = CREDIT_MS, credit_at;

static void once_init(void)
{
    pthread_condattr_t attr;
    pthread_condattr_init(&attr);
    pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
    pthread_cond_init(&changed, &attr);
    pthread_condattr_destroy(&attr);
}

int64_t ruya_bus_clock(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

/* The time of every deadline. It stands still but for `time_passed`, so wherever in its loop the thread is frozen, no
 * deadline is over before the messages that came meanwhile are read. */
int64_t ruya_bus_ran(void)
{
    return ran;
}

/* Once in each round of the loop, after a wait of up to `wait` ms (-1: no limit, and then nothing has a deadline: all of
 * it counts, for the pace). More than that and FROZEN_MS is time in which the process did not run. Not all of it is
 * taken away: a thread that is late in every round still comes to its deadlines. */
static void time_passed(int64_t wait)
{
    const int64_t clock = ruya_bus_clock(), most = wait < 0 ? INT64_MAX : wait + FROZEN_MS;
    ran += clock - looked < most ? clock - looked : most;
    looked = clock;
}

void ruya_bus_lock(void)
{
    pthread_once(&once, once_init);
    pthread_mutex_lock(&lock);
}

void ruya_bus_unlock(void)
{
    pthread_mutex_unlock(&lock);
}

void ruya_bus_changed(void)
{
    pthread_cond_broadcast(&changed);
}

int ruya_bus_wait(int64_t until)
{
    const struct timespec t = {.tv_sec = until / 1000, .tv_nsec = until % 1000 * 1000000};
    if (until < 0)
        return pthread_cond_wait(&changed, &lock), 1;
    return pthread_cond_timedwait(&changed, &lock, &t) != ETIMEDOUT;
}

int ruya_bus_forked(void)
{
    int pid = atomic_load(&thread_pid);
    return pid != 0 && pid != getpid();
}

void ruya_bus_say(const char *format, ...)
{
    char line[512];
    va_list args;
    if (!debug)
        return;
    va_start(args, format);
    vsnprintf(line, sizeof line, format, args);
    va_end(args);
    fprintf(stderr, "ruya: %s\n", line);
}

static void *run(void *unused);

/* The thread runs until the process ends, so its code must stay: a plugin with a copy of this file may be unloaded. */
static void stay_loaded(void)
{
    Dl_info self;
    void *address;
    void *(*function)(void *) = run;
    memcpy(&address, &function, sizeof address);
    if (dladdr(address, &self) && self.dli_fname)
        dlopen(self.dli_fname, RTLD_LAZY | RTLD_NOLOAD | RTLD_NODELETE); /* nothing for a program */
}

/* With the lock held. */
static int start_thread(void)
{
    const char *text = getenv("RUYA_DEBUG"); /* here, not on the thread: the game may call setenv later */
    pthread_attr_t attr;
    pthread_t thread;
    sigset_t all, before;
    int err;
    if (wake < 0 && (wake = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK)) < 0)
        return -errno;
    debug = text && strcmp(text, "1") == 0;
    stay_loaded();
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    /* The game's signals stay with the game's threads. */
    sigfillset(&all);
    pthread_sigmask(SIG_SETMASK, &all, &before);
    err = pthread_create(&thread, &attr, run, NULL);
    pthread_sigmask(SIG_SETMASK, &before, NULL);
    pthread_attr_destroy(&attr);
    if (err)
        return -err;
    atomic_store(&thread_pid, getpid());
    return 0;
}

int ruya_bus_post(ruya_bus_step *step, void (*fn)(void *arg), void *arg)
{
    const uint64_t one = 1;
    int r = 0;
    if (ruya_bus_forked())
        return -ECHILD;
    step->fn = fn;
    step->arg = arg;
    step->next = NULL;
    ruya_bus_lock();
    if (!atomic_load(&thread_pid))
        r = start_thread();
    if (r == 0) {
        *steps_end = step;
        steps_end = &step->next;
        /* It fails only when the counter is full, and then the thread is awake already. */
        if (write(wake, &one, sizeof one) < 0)
            r = 0;
    }
    ruya_bus_unlock();
    return r;
}

int ruya_bus_begin(ruya_bus_beginning *beginning, void (*fn)(void *arg))
{
    int start, r;
    ruya_bus_lock();
    start = !beginning->begun && ruya_bus_clock() >= beginning->at;
    beginning->begun |= start;
    r = beginning->begun ? 0 : -EAGAIN;
    ruya_bus_unlock();
    if (!start)
        return r;
    r = ruya_bus_post(&beginning->step, fn, NULL);
    if (r < 0) { /* no memory or no fd, which may pass */
        ruya_bus_lock();
        beginning->begun = 0;
        beginning->at = ruya_bus_clock() + BEGIN_PAUSE_MS;
        ruya_bus_unlock();
    }
    return r;
}

/* ---- Status words. The one table (ruya-roms.h, docs/developers/roms.md). */

int ruya_bus_status(const char *status)
{
    static const struct {
        const char *word;
        int err;
    } table[] = {
        {"ok", 0},
        {"busy", -EBUSY},
        {"rate-limited", -EBUSY},
        {"not-an-app", -EPERM},
        {"not-allowed", -EACCES},
        {"cancelled", -ECANCELED},
        {"not-found", -ENOENT},
        {"unavailable", -ENODEV},
        {"invalid-argument", -EINVAL},
        {"too-many-fds", -EIO}, /* cannot be: sd-bus takes any number, so the most there are is asked for */
        {"failed", -EIO},
    };
    for (size_t i = 0; i < sizeof table / sizeof table[0]; i++)
        if (strcmp(status, table[i].word) == 0)
            return table[i].err;
    ruya_bus_say("the console answered a word this library does not know: %s", status);
    return -EIO;
}

/* ---- Calls. */

int ruya_bus_busy(const ruya_bus_call *call)
{
    return call->state != IDLE;
}

int ruya_bus_sent(const ruya_bus_call *call)
{
    return call->state == SENT;
}

void ruya_bus_ask(ruya_bus_call *call)
{
    ruya_bus_call **end = &calls;
    ruya_bus_drop(call);
    call->state = QUEUED;
    call->tries = call->losses = call->alone = call->once = 0;
    call->next = NULL;
    while (*end)
        end = &(*end)->next;
    *end = call;
}

void ruya_bus_drop(ruya_bus_call *call)
{
    ruya_bus_call **at = &calls;
    if (call->state == IDLE)
        return;
    while (*at && *at != call)
        at = &(*at)->next;
    if (*at)
        *at = call->next;
    if (call->slot)
        sd.slot_unref(call->slot);
    call->slot = NULL;
    strays |= call->state == SENT && call->fds;
    call->state = IDLE;
}

static void answer(ruya_bus_call *call, int err, sd_bus_message *m)
{
    ruya_bus_drop(call);
    if (err)
        ruya_bus_say("%s: %s", call->member, strerror(-err));
    call->answered(call->arg, err, m);
}

static ruya_bus_call *first_call(int state)
{
    ruya_bus_call *call = calls;
    while (call && call->state != state)
        call = call->next;
    return call;
}

/* Every call that is not sent. An answer may ask for more, which then ends the same way. */
static void end_waiting(int err)
{
    ruya_bus_call *call;
    if (err == -ENOSYS && calls && access("/.flatpak-info", F_OK) == 0)
        ruya_bus_say("this is a Flatpak: on RuyaOS it needs --system-talk-name=" SERVICE " in its finish-args");
    while ((call = first_call(QUEUED)) || (call = first_call(PAUSED)))
        answer(call, err, NULL);
}

/* The call again after a pause: 0.5, 1, 2, 2... seconds; or its end, when that would pass BUSY_MS or nobody waits. */
static void again(ruya_bus_call *call, int err)
{
    const int64_t pause = call->tries == 0 ? 500 : call->tries == 1 ? 1000 : 2000;
    if (call->tries == 0)
        call->busy_since = ruya_bus_ran();
    if (call->once || ruya_bus_ran() + pause > call->busy_since + BUSY_MS) {
        answer(call, err, NULL);
        return;
    }
    if (call->slot)
        sd.slot_unref(call->slot);
    call->slot = NULL;
    call->tries++;
    call->at = ruya_bus_ran() + pause;
    call->state = PAUSED;
}

static int on_reply(sd_bus_message *m, void *arg, void *unused)
{
    ruya_bus_call *call = arg;
    const char *status = NULL, *name = sd.message_get_error(m) ? sd.message_get_error(m)->name : NULL;
    int err;
    (void)unused;
    if (name)
        ruya_bus_say("%s: %s", call->member, name);
    if (name && (strcmp(name, DBUS ".Error.NoReply") == 0 || strcmp(name, DBUS ".Error.Disconnected") == 0)) {
        sd.slot_unref(call->slot);
        call->slot = NULL;
        call->at = ruya_bus_ran() + LEAVING_MS;
        return 0;
    }
    call->state = ANSWERED;
    if (name) {
        if (strcmp(name, DBUS ".Error.ServiceUnknown") == 0 || strcmp(name, DBUS ".Error.NameHasNoOwner") == 0) {
            again(call, -EIO); /* it left just before the call; the word of that comes too */
        } else {
            const int absent = strcmp(name, DBUS ".Error.UnknownInterface") == 0 || strcmp(name, DBUS ".Error.UnknownMethod") == 0 ||
                               strcmp(name, DBUS ".Error.UnknownObject") == 0; /* a console without this part */
            answer(call, absent ? -ENOSYS : strcmp(name, DBUS ".Error.AccessDenied") == 0 ? -EPERM : -EIO, NULL);
        }
        return 0;
    }
    if (ruya_sd.message_read(m, "s", &status) <= 0) {
        answer(call, -EIO, NULL);
        return 0;
    }
    ruya_bus_say("%s: %s", call->member, status);
    err = ruya_bus_status(status);
    if (err == -EBUSY)
        again(call, err);
    else
        answer(call, err, err ? NULL : m);
    return 0;
}

static void send(ruya_bus_call *call)
{
    sd_bus_message *m = NULL;
    int r = sd.new_method_call(bus, &m, SERVICE, SERVICE_PATH, call->interface, call->member);
    if (r >= 0 && call->fill)
        r = call->fill(m, call->arg);
    if (r >= 0)
        r = sd.call_async(bus, &call->slot, m, on_reply, call, NO_TIMEOUT);
    sd.message_unref(m);
    if (r == -ENOTCONN || r == -ECONNRESET) { /* the connection died just now: this call's answer is lost with it */
        unusable = 1;
    } else if (r < 0) {
        ruya_bus_say("%s could not be sent: %s", call->member, strerror(-r));
        answer(call, r == -ENOMEM ? r : -EIO, NULL);
        return;
    }
    call->state = SENT;
    call->at = ruya_bus_ran() + REPLY_MS;
}

/* ---- The service: there or not. */

/* How long a call waits for a service that is not there. */
static int64_t back_until(void)
{
    return gone_at + (seen ? RETURN_MS : LOOK_MS);
}

/* The service forgot us, or its answers cannot reach us any more. */
static void service_left(void)
{
    ruya_bus_call *call;
    for (ruya_bus_part *part = parts; part; part = part->next)
        part->left();
    while ((call = first_call(SENT)))
        answer(call, -EIO, NULL);
}

static void set_owner(const char *name)
{
    if (ready && strcmp(name, owner) == 0)
        return;
    const int left = ready ? owner[0] != 0 : lost && owner_before[0] && strcmp(name, owner_before) != 0;
    const int back = !ready && lost && owner_before[0] && !left;
    const int came = name[0] && (ready ? !owner[0] : lost && !owner_before[0]);
    lost = 0;
    ready = connected_once = 1;
    attempts = 0;
    snprintf(owner, sizeof owner, "%s", name);
    gone_at = ruya_bus_ran();
    if (owner[0])
        seen = 1;
    ruya_bus_say(owner[0] ? "the console's service is there (%s)" : "the console's service is not there%s", owner);
    if (left)
        service_left();
    for (ruya_bus_part *part = parts; back && part; part = part->next)
        part->lost();
    for (ruya_bus_part *part = parts; came && part; part = part->next)
        if (part->came)
            part->came();
}

static int on_owner_changed(sd_bus_message *m, void *arg, void *unused)
{
    const char *name, *before, *after;
    (void)arg, (void)unused;
    /* Before the first answer of GetNameOwner this changes nothing: that answer is newer. */
    if (ready && ruya_sd.message_read(m, "sss", &name, &before, &after) > 0)
        set_owner(after);
    return 0;
}

static int on_owner(sd_bus_message *m, void *arg, void *unused)
{
    const char *name = "";
    (void)arg, (void)unused;
    /* sd-bus makes an error of its own when the connection ends: that says nothing about the service. */
    if (sd.message_get_error(m) ? strcmp(sd.message_get_error(m)->name, DBUS ".Error.NameHasNoOwner") != 0
                                : ruya_sd.message_read(m, "s", &name) <= 0)
        unusable = 1;
    else
        set_owner(name);
    return 0;
}

static int on_signal(sd_bus_message *m, void *arg, void *unused)
{
    ruya_bus_part *part = arg;
    const char *sender = sd.message_get_sender(m), *member = sd.message_get_member(m);
    (void)unused;
    if (sender && member && owner[0] && strcmp(sender, owner) == 0) {
        ruya_bus_say("signal %s", member);
        part->signal(member, m);
    }
    return 0;
}

/* Without this callback sd-bus closes the connection when a match is refused. The door's signals come to us alone,
 * with or without a match on the bus. */
static int on_matched(sd_bus_message *m, void *arg, void *unused)
{
    (void)m, (void)arg, (void)unused;
    return 0;
}

static int match_part(ruya_bus_part *part)
{
    return sd.match_signal_async(bus, NULL, SERVICE, SERVICE_PATH, part->interface, NULL, on_signal, on_matched, part);
}

void ruya_bus_join(ruya_bus_part *part)
{
    if (part->joined)
        return;
    part->joined = 1;
    part->next = parts;
    parts = part;
    if (bus)
        match_part(part);
}

/* ---- The connection. */

/* 0; -EMFILE; or -ENOSYS, and then there is no use in trying again. */
static int load(void)
{
    static int result = 1;
    static const struct {
        const char *name;
        void *slot;
    } functions[] = {
#define SD(member) {"sd_bus_" #member, &sd.member}
#define MESSAGE(member) {"sd_bus_" #member, &ruya_sd.member}
        SD(open_system), SD(process), SD(get_fd), SD(get_events), SD(get_timeout), SD(call_async),
        SD(match_signal_async), SD(add_match_async), SD(slot_unref), SD(message_unref), SD(message_get_error),
        SD(message_get_sender), SD(message_get_member), {"sd_bus_message_new_method_call", &sd.new_method_call},
        {"sd_bus_close_unref", &sd.close_unref},
        MESSAGE(message_append), MESSAGE(message_open_container), MESSAGE(message_close_container),
        MESSAGE(message_read), MESSAGE(message_enter_container), MESSAGE(message_exit_container),
        MESSAGE(message_skip), MESSAGE(message_at_end),
#undef SD
#undef MESSAGE
    };
    void *library;
    int fd;
    if (result <= 0)
        return result;
    /* dlopen does not say that no fd is free, and that passes. */
    fd = open("/dev/null", O_RDONLY | O_CLOEXEC);
    if (fd < 0 && (errno == EMFILE || errno == ENFILE))
        return -EMFILE;
    if (fd >= 0)
        close(fd);
    library = dlopen("libsystemd.so.0", RTLD_NOW | RTLD_LOCAL);
    if (!library) {
        ruya_bus_say("no libsystemd: %s", dlerror());
        return result = -ENOSYS;
    }
    for (size_t i = 0; i < sizeof functions / sizeof functions[0]; i++) {
        void *function = dlsym(library, functions[i].name);
        if (!function) {
            ruya_bus_say("this libsystemd has no %s", functions[i].name);
            return result = -ENOSYS;
        }
        memcpy(functions[i].slot, &function, sizeof function);
    }
    return result = 0;
}

static int connect_bus(void)
{
    sd_bus_message *m = NULL;
    int r = load();
    if (r < 0)
        return r;
    owner[0] = '\0';
    unusable = strays = 0;
    r = sd.open_system(&bus);
    if (r < 0) {
        bus = NULL;
        ruya_bus_say("no system bus: %s", strerror(-r));
        return r == -EMFILE || r == -ENFILE ? -EMFILE : connected_once ? -EIO : -ENOSYS;
    }
    /* First the word of every change, then who has the name now: the bus keeps the order. Of the service's name only:
     * what else comes and goes on the bus must not wake the game's process. */
    r = sd.add_match_async(bus, NULL,
                           "type='signal',sender='" DBUS "',path='/org/freedesktop/DBus',interface='" DBUS "',"
                           "member='NameOwnerChanged',arg0='" SERVICE "'",
                           on_owner_changed, on_matched, NULL);
    for (ruya_bus_part *part = parts; r >= 0 && part; part = part->next)
        r = match_part(part);
    if (r >= 0)
        r = sd.new_method_call(bus, &m, DBUS, "/org/freedesktop/DBus", DBUS, "GetNameOwner");
    if (r >= 0)
        r = ruya_sd.message_append(m, "s", SERVICE);
    if (r >= 0)
        r = sd.call_async(bus, NULL, m, on_owner, NULL, NO_TIMEOUT);
    sd.message_unref(m);
    if (r < 0) {
        bus = sd.close_unref(bus);
        return connected_once ? -EIO : -ENOSYS;
    }
    return 0;
}

/* How many answers with fds are awaited; with `alone` only those that must come alone. */
static int awaited_with_fds(int alone)
{
    int n = 0;
    for (ruya_bus_call *call = calls; call; call = call->next)
        n += call->state == SENT && call->fds && (call->alone || !alone);
    return n;
}

static int may_be_sent(const ruya_bus_call *call)
{
    return call->state == QUEUED && !(call->fds && awaited_with_fds(!call->alone));
}

/* No connection, and no more tries for now: whoever waits for one hears it. */
static void give_up(int err)
{
    attempts = 0;
    if (lost) { /* so what it had begun is as good as forgotten */
        lost = 0;
        service_left();
    }
    end_waiting(err);
}

/* The connection ended with `err`. sd-bus gives one of a few errors when an answer has more fds than this process may
 * open; the connection reads nothing sensible after it, so it is made anew. */
static void connection_lost(int err)
{
    const int no_room = err == -ECHRNG || err == -EXFULL || err == -EMFILE || err == -ENFILE;
    const int with_fds = awaited_with_fds(0);
    ruya_bus_call *call;
    ruya_bus_say("the connection to the bus ended: %s", strerror(-err));
    for (call = calls; call; call = call->next)
        if (call->slot)
            call->slot = sd.slot_unref(call->slot);
    bus = sd.close_unref(bus);
    if (ready) {
        lost = 1;
        memcpy(owner_before, owner, sizeof owner);
    }
    ready = 0;
    while ((call = first_call(SENT))) {
        if (no_room && call->fds && with_fds == 1 && !strays) {
            answer(call, -EMFILE, NULL);
        } else if (++call->losses > MAX_LOSSES) {
            answer(call, -EIO, NULL);
        } else {
            call->alone |= no_room && call->fds; /* one of several had too many, or a stray: which one? */
            call->state = QUEUED;
        }
    }
    connect_at = ruya_bus_ran() + CONNECT_PAUSE_MS;
    if (++attempts >= MAX_CONNECTS)
        give_up(connected_once ? -EIO : -ENOSYS);
}

/* A connection is needed: something waits to be sent, or something waits for the console's word. */
static int needs_bus(void)
{
    int waits = calls || timers;
    for (ruya_bus_part *part = parts; part; part = part->next)
        waits |= part->listens;
    return first_call(QUEUED) || (lost && waits);
}

/* ---- The loop. */

void ruya_bus_never(ruya_bus_timer *timer)
{
    ruya_bus_timer **at = &timers;
    if (!timer->on)
        return;
    while (*at && *at != timer)
        at = &(*at)->next;
    if (*at)
        *at = timer->next;
    timer->on = 0;
}

void ruya_bus_later(ruya_bus_timer *timer, int64_t ms, void (*fn)(void *arg), void *arg)
{
    ruya_bus_never(timer);
    timer->fn = fn;
    timer->arg = arg;
    timer->at = ruya_bus_ran() + ms;
    timer->on = 1;
    timer->next = timers;
    timers = timer;
}

void ruya_bus_retry_soon(ruya_bus_retry *retry)
{
    retry->ms = 0;
}

void ruya_bus_worked(ruya_bus_retry *retry)
{
    retry->worked = 1;
    ruya_bus_retry_soon(retry);
}

int ruya_bus_retry_later(ruya_bus_retry *retry, int err, ruya_bus_timer *timer, void (*fn)(void *arg))
{
    if ((err == -ENOSYS || err == -EPERM) && !retry->worked) {
        ruya_bus_never(timer);
        return 0;
    }
    retry->ms = retry->ms ? retry->ms * 2 : FIRST_RETRY_MS;
    if (retry->ms > LAST_RETRY_MS)
        retry->ms = LAST_RETRY_MS;
    ruya_bus_later(timer, retry->ms, fn, NULL);
    return 1;
}

static void run_steps(void)
{
    uint64_t count;
    ruya_bus_step *step, *next;
    ruya_bus_lock();
    if (read(wake, &count, sizeof count) < 0)
        count = 0; /* nobody woke us */
    step = steps;
    steps = NULL;
    steps_end = &steps;
    ruya_bus_unlock();
    for (; step; step = next) {
        next = step->next; /* fn may free the step */
        step->fn(step->arg);
    }
}

/* What is due: each may change the lists, so the look starts anew after it. */
static void run_due(void)
{
    ruya_bus_timer *timer;
    ruya_bus_call *call;
again:
    for (call = calls; call; call = call->next)
        if (call->at <= ruya_bus_ran()) {
            if (call->state == PAUSED) {
                call->state = QUEUED;
            } else if (call->state == SENT) {
                ruya_bus_say("%s: no answer", call->member);
                answer(call, -EIO, NULL);
                goto again;
            }
        }
    for (timer = timers; timer; timer = timer->next)
        if (timer->at <= ruya_bus_ran()) {
            ruya_bus_never(timer);
            timer->fn(timer->arg);
            goto again;
        }
}

/* Sends what waits, as far as the connection, the service and the pace allow. */
static void send_waiting(void)
{
    ruya_bus_call *call;
    int r;
    if (!bus) {
        if (!needs_bus() || ruya_bus_ran() < connect_at)
            return;
        r = connect_bus();
        if (r < 0 && lost && r != -EMFILE && ++attempts < MAX_CONNECTS)
            connect_at = ruya_bus_ran() + CONNECT_PAUSE_MS;
        else if (r < 0)
            give_up(r);
        return;
    }
    if (!ready || unusable || !first_call(QUEUED))
        return;
    if (!owner[0]) {
        if (ruya_bus_ran() >= back_until())
            end_waiting(seen ? -EIO : -ENOSYS);
        return;
    }
    credit += ruya_bus_ran() - credit_at;
    credit_at = ruya_bus_ran();
    if (credit > CREDIT_MS)
        credit = CREDIT_MS;
again:
    for (call = calls; call && !unusable; call = call->next)
        if (may_be_sent(call) && (credit >= CALL_COSTS_MS || call->urgent)) {
            credit -= CALL_COSTS_MS;
            send(call); /* which may change the list */
            goto again;
        }
}

/* Until something is due, in ms: -1 when nothing is. */
static int64_t next_due(void)
{
    int64_t due = !bus && needs_bus() ? connect_at : INT64_MAX;
    /* A deadline also while no call waits: the next one may come when the process was frozen meanwhile. */
    if (ready && !owner[0] && ruya_bus_ran() < back_until())
        due = back_until();
    for (ruya_bus_timer *timer = timers; timer; timer = timer->next)
        if (timer->at < due)
            due = timer->at;
    for (ruya_bus_call *call = calls; call; call = call->next) {
        int64_t at = call->at;
        if (call->state == QUEUED) {
            if (!ready)
                continue; /* the bus answers, or the connection ends */
            if (owner[0] && !may_be_sent(call))
                continue; /* the answer it waits for comes first */
            at = owner[0] ? credit_at + CALL_COSTS_MS - credit : back_until();
        }
        if (at < due)
            due = at;
    }
    if (due == INT64_MAX)
        return -1;
    due -= ruya_bus_ran();
    return due < 0 ? 0 : due > LOOK_EVERY_MS ? LOOK_EVERY_MS : due;
}

static void *run(void *unused)
{
    (void)unused;
    pthread_setname_np(pthread_self(), "ruya");
    ran = looked = credit_at = ruya_bus_clock();
    for (;;) {
        struct pollfd fds[2] = {{.fd = wake, .events = POLLIN}, {.fd = -1, .events = 0}};
        int64_t wait;
        int r = 1;
        uint64_t usec = UINT64_MAX;
        run_steps();
        run_due();
        send_waiting();
        wait = next_due();
        if (bus) {
            fds[1].fd = sd.get_fd(bus);
            r = sd.get_events(bus);
            fds[1].events = (short)(r > 0 ? r : 0);
            /* Its own time-outs: only those of the first words with the bus. */
            if (sd.get_timeout(bus, &usec) > 0 && usec != UINT64_MAX) {
                int64_t own = (int64_t)(usec / 1000) + 1 - ruya_bus_clock();
                own = usec == 0 || own < 0 ? 0 : own;
                if (wait < 0 || own < wait)
                    wait = own > LOOK_EVERY_MS ? LOOK_EVERY_MS : own;
            }
        }
        poll(fds, 2, (int)wait);
        time_passed(wait);
        /* Every message that is there, before any deadline is looked at. */
        r = 1;
        while (bus && r > 0 && !unusable)
            r = sd.process(bus, NULL);
        if (bus && (r < 0 || unusable))
            connection_lost(r < 0 ? r : -ECONNRESET);
    }
    return NULL;
}
#else
typedef int ruya_bus_is_empty_here; /* a file of C has at least one declaration */
#endif
