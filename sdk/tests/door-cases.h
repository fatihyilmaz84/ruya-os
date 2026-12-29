/* SPDX-License-Identifier: CC0-1.0 */
/*
 * What the tests of the parts that use the console's door share: the cases' runner, a clock that can go ahead, a
 * connection that can end, a bus that hangs up. Each case runs in a process of its own, on a bus of its own with a
 * door of its own (fake-door.h), because the library has one connection and one thread for the life of a process.
 * Many cases wait for real time-outs, so they run beside each other.
 *
 * A program that includes this is linked with --wrap for dlopen, poll, clock_gettime and read (Makefile), and needs
 * _GNU_SOURCE.
 */
#ifndef DOOR_CASES_H
#define DOOR_CASES_H

#include <dlfcn.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <sys/resource.h>
#include <sys/stat.h>

#include "fake-door.h"
#include "temp-folder.h"

struct test {
    const char *name;
    void (*run)(void);
    int come; /* the service is there from the start */
};
#define TEST(name) {#name, name, 1}

static struct {
    const char *of; /* "roms" for test-roms */
    const struct test *tests;
    size_t count;
    void (*after)(void); /* at the end of each case; or NULL */
    char **only;         /* the names of the cases to run, then NULL; none: all */
} cases;

static char folder[PATH_MAX - 256]; /* this case's own; its run/ is XDG_RUNTIME_DIR */
static struct door *door;
static int failed;
static int no_library; /* dlopen finds nothing */

void *__real_dlopen(const char *name, int flags);
void *__wrap_dlopen(const char *name, int flags);
void *__wrap_dlopen(const char *name, int flags)
{
    return no_library ? NULL : __real_dlopen(name, flags);
}

#define CHECK(condition, ...)                                                                                          \
    do {                                                                                                               \
        if (!(condition)) {                                                                                            \
            failed++;                                                                                                  \
            fprintf(stderr, "test-%s: line %d: %s: ", cases.of, __LINE__, #condition);                             \
            fprintf(stderr, __VA_ARGS__);                                                                              \
            fputc('\n', stderr);                                                                                       \
        }                                                                                                              \
    } while (0)

static void says(enum method method, const char *word, int times)
{
    snprintf(door->on[method].word, sizeof door->on[method].word, "%s", word);
    door->on[method].times = times;
}

#define UNTIL(condition)                                                                                               \
    do {                                                                                                               \
        int64_t begin_ = ms_now();                                                                                     \
        while (!(condition) && ms_now() - begin_ < 20000)                                                              \
            usleep(2000);                                                                                              \
        CHECK(condition, "not within 20 s");                                                                           \
    } while (0)

static void restart(int hidden_ms)
{
    door->do_leave = 1;
    UNTIL(!door->do_leave);
    usleep((useconds_t)hidden_ms * 1000);
    for (int i = 0; i < METHODS; i++)
        door->on[i].hang = 0;
    door->do_come = 1;
    UNTIL(!door->do_come);
}

/* A bus that takes the connection and ends it: no answer about the service, and no reason to go on for ever. */
static int slamming; /* the socket that listens */
static atomic_int slammed;

static void *slam(void *unused)
{
    (void)unused;
    for (;;) {
        char words[500];
        int fd = accept(slamming, NULL, NULL);
        if (fd < 0)
            return NULL;
        slammed++;
        if (read(fd, words, sizeof words) >= 0) /* the client's first words: it takes itself for connected */
            usleep(20000);
        close(fd);
    }
}

/* It is the system bus from now on. */
static pthread_t slam_here(void)
{
    struct sockaddr_un at = {.sun_family = AF_UNIX};
    char address[200];
    pthread_t thread;
    snprintf(at.sun_path, sizeof at.sun_path, "%.90s/slam", folder);
    snprintf(address, sizeof address, "unix:path=%s", at.sun_path);
    slamming = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    CHECK(bind(slamming, (struct sockaddr *)&at, sizeof at) == 0 && listen(slamming, 8) == 0, "%s", at.sun_path);
    pthread_create(&thread, NULL, slam, NULL);
    setenv("DBUS_SYSTEM_BUS_ADDRESS", address, 1);
    return thread;
}

/* ---- Time, and the connection. */

/* Long waits in a few seconds: with `fast` each wait of the library's thread is a hundredth of
 * what it asked for, and its clock goes on by the rest. */
static atomic_int fast;
static atomic_llong ahead_ms;
static atomic_int bus_fd; /* the library's connection, from its last wait */
static atomic_int bus_wait, bus_waits; /* how long that wait may last (-1: no limit), and how many there were */

/* The thread's clock alone goes ahead: the test's own waits stay real. `freeze_at` n: at the n-th thing the thread does
 * from now on (into and out of its wait, reading its eventfd, before and after each look at the clock) the process is
 * as if frozen, for longer than any deadline. `busy_ms`: each round of the thread's loop has so much work. */
#define FREEZE_MS 700000
static _Thread_local int library;
static atomic_int freeze_at, busy_ms;
static _Atomic(const char *) froze_at;

static void point(const char *what)
{
    if (library && freeze_at > 0 && atomic_fetch_sub(&freeze_at, 1) == 1) {
        ahead_ms += FREEZE_MS;
        froze_at = what;
    }
}

int __real_poll(struct pollfd *fds, nfds_t n, int ms);
int __real_clock_gettime(clockid_t clock, struct timespec *t);

int __wrap_poll(struct pollfd *fds, nfds_t n, int ms)
{
    const int shorter = fast && ms > 0;
    int r;
    if (n == 2) {
        bus_fd = fds[1].fd;
        library = 1;
        bus_wait = ms;
        bus_waits++;
    }
    point("into the wait");
    r = __real_poll(fds, n, shorter ? ms / 100 : ms);
    if (shorter && r == 0)
        ahead_ms += ms;
    point("out of the wait");
    return r;
}

int __wrap_clock_gettime(clockid_t clock, struct timespec *t)
{
    int r;
    point("before a look at the clock");
    r = __real_clock_gettime(clock, t);
    if (library) {
        t->tv_sec += ahead_ms / 1000;
        t->tv_nsec += ahead_ms % 1000 * 1000000;
        if (t->tv_nsec >= 1000000000) {
            t->tv_nsec -= 1000000000;
            t->tv_sec++;
        }
    }
    point("after a look at the clock");
    return r;
}

/* With `cut` the connection dies at the first thing the library's thread does after a wait: it reads its eventfd. */
static atomic_int cut;

ssize_t __real_read(int fd, void *to, size_t n);
ssize_t __wrap_read(int fd, void *to, size_t n);
ssize_t __wrap_read(int fd, void *to, size_t n)
{
    ssize_t r = __real_read(fd, to, n);
    if (r == sizeof(uint64_t) && atomic_exchange(&cut, 0))
        shutdown(bus_fd, SHUT_RDWR);
    if (library) {
        ahead_ms += busy_ms;
        point("at its eventfd");
    }
    return r;
}

/* Room for so many open files; what it was before. */
static struct rlimit room_for(rlim_t files)
{
    struct rlimit before, low;
    getrlimit(RLIMIT_NOFILE, &before);
    low = before;
    low.rlim_cur = files;
    setrlimit(RLIMIT_NOFILE, &low);
    return before;
}

/* ---- The runner. */

#define BESIDE 8
#define LONGEST_S 100

static void run_test(const struct test *test, const char *in)
{
    char run[PATH_MAX];
    snprintf(folder, sizeof folder, "%s/%.60s", in, test->name);
    snprintf(run, sizeof run, "%s/run", folder);
    if (mkdir(folder, 0700) < 0 || mkdir(run, 0700) < 0) {
        perror(folder);
        exit(1);
    }
    setenv("XDG_RUNTIME_DIR", run, 1);
    alarm(LONGEST_S);
    door = start_door(folder, test->come);
    test->run();
    if (cases.after)
        cases.after();
    exit(failed != 0);
}

static int asked_for(const char *name, char **names)
{
    if (!*names)
        return 1;
    for (; *names; names++)
        if (strcmp(*names, name) == 0)
            return 1;
    return 0;
}

static void run_all(const char *in)
{
    pid_t *pids = calloc(cases.count, sizeof *pids);
    size_t next = 0;
    int now = 0, ran = 0, bad = 0;
    while (next < cases.count || now > 0) {
        int status;
        pid_t pid;
        if (next < cases.count && now < BESIDE) {
            if (asked_for(cases.tests[next].name, cases.only)) {
                if ((pids[next] = fork()) == 0)
                    run_test(&cases.tests[next], in);
                now++;
                ran++;
            }
            next++;
            continue;
        }
        pid = wait(&status);
        for (size_t i = 0; i < cases.count; i++)
            if (pids[i] == pid && pid > 0) {
                now--;
                if (status != 0) {
                    bad++;
                    fprintf(stderr, "test-%s: FAILED: %s (%s %d)\n", cases.of, cases.tests[i].name,
                            WIFSIGNALED(status) ? "signal" : "exit", WIFSIGNALED(status) ? WTERMSIG(status) : WEXITSTATUS(status));
                }
            }
    }
    if (bad || !ran) {
        fprintf(stderr, "test-%s: %d of %d cases FAILED\n", cases.of, bad, ran);
        exit(1);
    }
    free(pids);
    printf("test-%s: ok (%d cases)\n", cases.of, ran);
}

/* What main returns. */
static int run_cases(const char *of, const struct test *tests, size_t count, void (*after)(void), char **only)
{
    cases.of = of;
    cases.tests = tests;
    cases.count = count;
    cases.after = after;
    cases.only = only;
    return in_temp_folder(of, run_all);
}

#endif
