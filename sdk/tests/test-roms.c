/* SPDX-License-Identifier: CC0-1.0 */
/*
 * ruya-roms against a door that says what the test tells it to (fake-door.h). Each case runs in a process of its
 * own, on a bus of its own, because the library has one connection and one thread for the life of a process; and at
 * its end no fd and no folder may be left. Many cases wait for real time-outs, so they run beside each other.
 *
 *     test-roms [<case>...]     all of them, or those named
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <sys/resource.h>
#include <sys/stat.h>

#include "fake-door.h"
#include "ruya-roms.h"
#include "temp-folder.h"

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
            fprintf(stderr, "test-roms: line %d: %s: ", __LINE__, #condition);                                         \
            fprintf(stderr, __VA_ARGS__);                                                                              \
            fputc('\n', stderr);                                                                                       \
        }                                                                                                              \
    } while (0)

/* ---- Helpers. */

#define ID1 "10000000000000000000000000000001"
#define ID2 "20000000000000000000000000000002"
#define ID3 "30000000000000000000000000000003"
#define SHA_A "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
#define SHA_B "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
#define SHA_C "cccccccccccccccccccccccccccccccccccccccc"

static void rom(int n, const char *id, const char *system, const char *sha1, uint32_t members)
{
    struct fake_rom *r = &door->roms[n];
    snprintf(r->id, sizeof r->id, "%s", id);
    snprintf(r->system, sizeof r->system, "%s", system);
    snprintf(r->sha1, sizeof r->sha1, "%s", sha1);
    snprintf(r->title, sizeof r->title, "Title %.1s", id);
    r->members = members;
}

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

/* The console's answer to the open question. */
static void give(const char *status, const char *id1, const char *id2)
{
    snprintf(door->answer, sizeof door->answer, "%s", status);
    snprintf(door->answer_ids[0], sizeof door->answer_ids[0], "%s", id1 ? id1 : "");
    snprintf(door->answer_ids[1], sizeof door->answer_ids[1], "%s", id2 ? id2 : "");
    door->do_answer = 1;
    UNTIL(!door->do_answer);
}

static void held_changed(int held)
{
    door->held = held;
    door->do_held = 1;
    UNTIL(!door->do_held);
}

/* The end of an ask: its rom, or its error. */
static ruya_rom *end(ruya_roms_ask *ask, int want, const char *what)
{
    ruya_rom *got = NULL;
    int r = ruya_roms_wait(ask, 60000), took;
    CHECK(r == want, "%s: it ended with %d (%s), not %d", what, r, r < 0 ? strerror(-r) : "", want);
    took = ruya_roms_take(ask, &got);
    CHECK(took == (want == 1 ? 0 : want == 0 ? -EAGAIN : want), "%s: take says %d", what, took);
    CHECK((got != NULL) == (took == 0), "%s: a ROM beside an error", what);
    ruya_roms_ask_free(ask);
    return got;
}

/* The same for a ROM that must be this one; it is closed. */
static void end_with(ruya_roms_ask *ask, const char *id, const char *what)
{
    ruya_rom *got = end(ask, 1, what);
    CHECK(got && strcmp(ruya_roms_info(got)->id, id) == 0, "%s: another ROM: %s", what, got ? ruya_roms_info(got)->id : "none");
    ruya_roms_close(got);
}

static ruya_rom_info info_of(const char *id)
{
    ruya_rom_info info = {.id = id};
    return info;
}

static ruya_roms_ask *open_id(const char *id)
{
    const ruya_rom_info info = info_of(id);
    ruya_roms_ask *ask;
    int r = ruya_roms_open(&info, &ask);
    CHECK(r == 0, "open: %d", r);
    return ask;
}

static int reads(const char *path, const char *want)
{
    char got[400];
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    ssize_t n = fd < 0 ? -1 : read(fd, got, sizeof got - 1);
    if (fd >= 0)
        close(fd);
    if (n < 0)
        return 0;
    got[n] = '\0';
    return strcmp(got, want) == 0;
}

/* The fds of this process that are a file of the door (it deletes them) or a pipe. */
static int rom_fds(void)
{
    char name[300], target[300];
    int n = 0;
    struct dirent *e;
    DIR *d = opendir("/proc/self/fd");
    while (d && (e = readdir(d))) {
        ssize_t len;
        snprintf(name, sizeof name, "/proc/self/fd/%s", e->d_name);
        len = readlink(name, target, sizeof target - 1);
        target[len < 0 ? 0 : len] = '\0';
        n += strstr(target, "ruya-fake") != NULL;
    }
    if (d)
        closedir(d);
    return n;
}

/* So many are left. The library's thread tells the answer before it lets the message go, whose own copies of the fds
 * are closed a moment later: wait for that. */
#define ROM_FDS(want) UNTIL(rom_fds() == (want))

static int folders(void)
{
    char at[PATH_MAX];
    int n = 0;
    struct dirent *e;
    DIR *d;
    snprintf(at, sizeof at, "%s/run/ruya-roms", folder);
    d = opendir(at);
    while (d && (e = readdir(d)))
        n += strcmp(e->d_name, ".") != 0 && strcmp(e->d_name, "..") != 0;
    if (d)
        closedir(d);
    return n;
}

/* ---- The table: each word of the door, on each call. */

static const struct {
    const char *word;
    int err;
} words[] = {
    {"not-an-app", -EPERM},      {"not-allowed", -EACCES},   {"cancelled", -ECANCELED}, {"not-found", -ENOENT},
    {"unavailable", -ENODEV},    {"invalid-argument", -EINVAL}, {"too-many-fds", -EIO}, {"failed", -EIO},
    {"a-new-word", -EIO},        {"!AccessDenied", -EPERM},  {"!UnknownMethod", -EIO},
};
#define WORDS (sizeof words / sizeof words[0])

static void words_of_list(void)
{
    for (size_t i = 0; i < WORDS; i++) {
        ruya_roms_ask *ask = NULL;
        says(LIST_ROMS, words[i].word, 1);
        CHECK(ruya_roms_started(NULL, &ask) == 0, "started");
        end(ask, words[i].err, words[i].word);
        CHECK(door->on[LIST_ROMS].calls == (int)i + 1, "%s was asked again", words[i].word);
    }
}

static void words_of_request(void)
{
    for (size_t i = 0; i < WORDS; i++) {
        ruya_roms_ask *ask = NULL;
        says(REQUEST, words[i].word, 1);
        CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
        end(ask, words[i].err, words[i].word);
        CHECK(door->on[REQUEST].calls == (int)i + 1, "%s was asked again", words[i].word);
    }
}

static void words_of_open(void)
{
    rom(0, ID1, "snes", SHA_A, 1);
    for (size_t i = 0; i < WORDS; i++) {
        says(OPEN_ROM, words[i].word, 1);
        end(open_id(ID1), words[i].err, words[i].word);
        CHECK(door->on[OPEN_ROM].calls == (int)i + 1, "%s was asked again", words[i].word);
    }
    end_with(open_id(ID1), ID1, "ok");
}

static void words_of_the_answer(void)
{
    static const struct {
        const char *word;
        int err;
    } answers[] = {{"cancelled", -ECANCELED}, {"failed", -EIO}, {"a-new-word", -EIO}, {"ok", -EIO}};
    for (size_t i = 0; i < sizeof answers / sizeof answers[0]; i++) {
        ruya_roms_ask *ask = NULL;
        CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
        UNTIL(door->on[REQUEST].calls == (int)i + 1);
        give(answers[i].word, NULL, NULL); /* the last one: "ok" without a ROM */
        end(ask, answers[i].err, answers[i].word);
    }
    CHECK(door->on[CANCEL].calls == 0, "a question that ended was withdrawn");
}

/* ---- Busy, and the library's own pace. */

static void busy_then_ok(void)
{
    ruya_roms_ask *ask;
    int64_t begin = ms_now();
    rom(0, ID1, "snes", SHA_A, 1);
    says(OPEN_ROM, "busy", 2);
    ask = open_id(ID1);
    CHECK(ruya_roms_wait(ask, 300) == 0, "it did not wait");
    end_with(ask, ID1, "busy twice");
    CHECK(ms_now() - begin >= 1500 && ms_now() - begin < 4000, "after %d ms", (int)(ms_now() - begin));
    says(LIST_ROMS, "rate-limited", 1);
    door->held = 1;
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    end_with(ask, ID1, "rate-limited once");
}

static void busy_for_ever(void)
{
    int64_t begin = ms_now();
    says(OPEN_ROM, "busy", -1);
    end(open_id(ID1), -EBUSY, "busy for ever");
    CHECK(ms_now() - begin > 11000 && ms_now() - begin < 17000, "after %d ms", (int)(ms_now() - begin));
    CHECK(door->on[OPEN_ROM].calls >= 7 && door->on[OPEN_ROM].calls <= 10, "%d calls", door->on[OPEN_ROM].calls);
}

static void pace(void)
{
    ruya_roms_ask *asks[10];
    const int64_t *at = door->on[OPEN_ROM].at;
    rom(0, ID1, "snes", SHA_A, 1);
    for (int i = 0; i < 10; i++)
        asks[i] = open_id(ID1);
    for (int i = 0; i < 10; i++)
        end_with(asks[i], ID1, "one of ten");
    CHECK(at[5] - at[0] < 500, "the first six took %d ms", (int)(at[5] - at[0]));
    for (int i = 6; i < 10; i++)
        CHECK(at[i] - at[0] > (i - 5) * 700 - 300, "call %d came after %d ms", i + 1, (int)(at[i] - at[0]));
}

/* ---- Nobody there. */

static void nothing_there(const char *what)
{
    int64_t begin = ms_now();
    ruya_roms_ask *ask = NULL;
    CHECK(ruya_roms_started_or_pick("snes", &ask) == 0, "%s", what);
    end(ask, -ENOSYS, what);
    CHECK(ruya_roms_list(NULL, 1, &ask) == 0, "%s", what);
    end(ask, -ENOSYS, what);
    CHECK(ms_now() - begin < 1000, "%s: only after %d ms", what, (int)(ms_now() - begin));
}

static void without_libsystemd(void)
{
    no_library = 1;
    nothing_there("no libsystemd");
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

static void a_bus_that_hangs_up(void)
{
    struct sockaddr_un at = {.sun_family = AF_UNIX};
    char address[200];
    pthread_t thread;
    int64_t begin = ms_now();
    snprintf(at.sun_path, sizeof at.sun_path, "%.90s/slam", folder);
    snprintf(address, sizeof address, "unix:path=%s", at.sun_path);
    slamming = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    CHECK(bind(slamming, (struct sockaddr *)&at, sizeof at) == 0 && listen(slamming, 8) == 0, "%s", at.sun_path);
    pthread_create(&thread, NULL, slam, NULL);
    setenv("DBUS_SYSTEM_BUS_ADDRESS", address, 1);
    end(open_id(ID1), -ENOSYS, "a bus that hangs up");
    CHECK(ms_now() - begin > 400 && ms_now() - begin < 3000, "after %d ms", (int)(ms_now() - begin));
    CHECK(slammed == 3, "%d connections", slammed);
    usleep(1000000);
    CHECK(slammed == 3, "%d connections, and nobody asked", slammed);
    shutdown(slamming, SHUT_RDWR);
    pthread_join(thread, NULL);
    close(slamming);
}

/* A plugin with a copy of the library is unloaded with an ask on its way: the thread's code stays. */
static void in_a_plugin(void)
{
    char path[PATH_MAX];
    ssize_t len = readlink("/proc/self/exe", path, sizeof path - 20);
    int (*started)(const char *system, ruya_roms_ask **out);
    ruya_roms_ask *ask;
    void *plugin, *function;
    path[len > 0 ? len : 0] = '\0';
    snprintf(strrchr(path, '/'), 20, "/roms-plugin.so");
    plugin = __real_dlopen(path, RTLD_NOW | RTLD_LOCAL);
    CHECK(plugin, "%s: %s", path, plugin ? "" : dlerror());
    if (!plugin)
        return;
    function = dlsym(plugin, "ruya_roms_started");
    memcpy(&started, &function, sizeof started);
    CHECK(started(NULL, &ask) == 0, "started");
    UNTIL(door->on[LIST_ROMS].calls == 1);
    dlclose(plugin);
    plugin = __real_dlopen(path, RTLD_NOW | RTLD_NOLOAD);
    CHECK(plugin, "it was unloaded under its thread");
    usleep(plugin ? 1500000 : 0);
}

static void without_a_bus(void)
{
    setenv("DBUS_SYSTEM_BUS_ADDRESS", "unix:path=/nonexistent", 1);
    nothing_there("no bus");
}

/* Also: the service that comes late is used, and once it is known to be missing nothing waits again. */
static void without_the_service(void)
{
    int64_t begin = ms_now();
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    end(open_id(ID1), -ENOSYS, "no service");
    CHECK(ms_now() - begin >= 1900 && ms_now() - begin < 3500, "after %d ms", (int)(ms_now() - begin));
    begin = ms_now();
    end(open_id(ID1), -ENOSYS, "no service, again");
    CHECK(ms_now() - begin < 500, "again after %d ms", (int)(ms_now() - begin));
    door->do_come = 1;
    UNTIL(!door->do_come);
    usleep(100000);
    ask = open_id(ID1);
    end_with(ask, ID1, "the service came");
}

static void the_service_comes(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    ask = open_id(ID1);
    CHECK(ruya_roms_wait(ask, 1000) == 0, "it ended before the service came");
    door->do_come = 1;
    end_with(ask, ID1, "the service came after 1 s");
}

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

static void restart_in_the_list(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    door->held = 1;
    door->on[LIST_ROMS].hang = 1;
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    UNTIL(door->on[LIST_ROMS].calls == 1);
    restart(3000); /* longer than the wait for a service that was never there */
    end_with(ask, ID1, "a restart in the list");
}

static void restart_in_the_question(void)
{
    ruya_roms_ask *ask;
    ruya_rom *open;
    rom(0, ID1, "snes", SHA_A, 1);
    open = end(open_id(ID1), 1, "before");
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 1);
    usleep(100000);
    restart(0);
    UNTIL(door->on[REQUEST].calls == 2); /* the question is asked anew */
    usleep(100000);
    door->held = 1;
    give("ok", ID1, NULL);
    end_with(ask, ID1, "a restart in the question");
    CHECK(door->on[CANCEL].calls == 0, "a question that the service forgot was withdrawn");
    CHECK(pread(ruya_roms_fd(open, 0), (char[1]){0}, 1, 0) == 1, "an open ROM does not read after a restart");
    ruya_roms_close(open);
}

static void restart_in_the_opening(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    door->on[OPEN_ROM].hang = 1;
    ask = open_id(ID1);
    UNTIL(door->on[OPEN_ROM].calls == 1);
    restart(0);
    end_with(ask, ID1, "a restart in the opening");
}

static void restart_for_ever(void)
{
    ruya_roms_ask *ask;
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    for (int i = 0; i < 3; i++) {
        UNTIL(door->on[REQUEST].calls == i + 1);
        usleep(100000);
        restart(0);
    }
    end(ask, -EIO, "three restarts");
    CHECK(door->on[REQUEST].calls == 3, "asked %d times", door->on[REQUEST].calls);
}

static void the_service_stays_away(void)
{
    ruya_roms_ask *ask;
    int64_t begin;
    door->on[OPEN_ROM].hang = 1;
    ask = open_id(ID1);
    UNTIL(door->on[OPEN_ROM].calls == 1);
    door->do_leave = 1;
    begin = ms_now();
    end(ask, -EIO, "it does not come back");
    CHECK(ms_now() - begin > 9000 && ms_now() - begin < 12500, "after %d ms", (int)(ms_now() - begin));
}

static void no_answer(void)
{
    int64_t begin = ms_now();
    door->on[OPEN_ROM].hang = 1;
    end(open_id(ID1), -EIO, "no answer");
    CHECK(ms_now() - begin > 29000 && ms_now() - begin < 33000, "after %d ms", (int)(ms_now() - begin));
}

/* ---- The ROM it was started with. */

static void started_before(void)
{
    ruya_roms_ask *ask;
    rom(0, ID2, "psx", SHA_B, 1);
    rom(1, ID1, "snes", SHA_A, 1);
    door->held = 2;
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    end_with(ask, ID1, "of the system");
    CHECK(ruya_roms_started(NULL, &ask) == 0, "started");
    end_with(ask, ID1, "of any system: the lowest id");
    CHECK(ruya_roms_started_or_pick("snes", &ask) == 0, "started or pick");
    end_with(ask, ID1, "started or pick");
    CHECK(door->on[REQUEST].calls == 0, "the player was asked");
}

static void started_meanwhile(void)
{
    ruya_roms_ask *ask;
    int64_t begin = ms_now();
    rom(0, ID1, "snes", SHA_A, 1);
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    CHECK(ruya_roms_wait(ask, 1000) == 0, "it ended before the console's word");
    CHECK(door->on[LIST_ROMS].calls == 1, "it asked %d times without a word of the console", door->on[LIST_ROMS].calls);
    held_changed(1);
    end_with(ask, ID1, "started meanwhile");
    CHECK(ms_now() - begin < 4000, "after %d ms", (int)(ms_now() - begin));
}

/* The word comes while the first list is on its way: it is looked at again. */
static void started_in_the_gap(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    UNTIL(door->on[LIST_ROMS].calls == 1);
    CHECK(ruya_roms_wait(ask, 200) == 0, "it ended");
    door->on[LIST_ROMS].hang = 1;
    held_changed(0);
    UNTIL(door->on[LIST_ROMS].calls == 2);
    held_changed(0);
    usleep(100000);
    door->on[LIST_ROMS].hang = 0;
    UNTIL(door->on[LIST_ROMS].calls == 3);
    held_changed(1);
    end_with(ask, ID1, "started in the gap");
}

static void started_never(void)
{
    ruya_roms_ask *ask;
    int64_t begin = ms_now();
    rom(0, ID2, "psx", SHA_B, 1);
    door->held = 1;
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    end(ask, -ENOENT, "never started with one");
    CHECK(ms_now() - begin > 7900 && ms_now() - begin < 10000, "after %d ms", (int)(ms_now() - begin));
    CHECK(door->on[LIST_ROMS].calls == 2, "%d lists", door->on[LIST_ROMS].calls);
    CHECK(door->on[REQUEST].calls == 0, "the player was asked");
}

/* The question is open when the console hands over the ROM it started us with: that one is used, the card goes. */
static void started_beside_the_question(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    door->on[REQUEST].hang = 1;
    CHECK(ruya_roms_started_or_pick("snes", &ask) == 0, "started or pick");
    UNTIL(door->on[REQUEST].calls == 1);
    CHECK(strcmp(door->scope, "pick") == 0, "it asked for %s", door->scope);
    held_changed(1); /* before the question has a name */
    usleep(100000);
    CHECK(door->on[LIST_ROMS].calls == 1, "it looked before it could withdraw the question");
    door->on[REQUEST].hang = 0;
    end_with(ask, ID1, "beside the question");
    UNTIL(door->on[CANCEL].calls == 1);
}

static void picked_is_not_started(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    CHECK(ruya_roms_started_or_pick("snes", &ask) == 0, "started or pick");
    UNTIL(door->on[REQUEST].calls == 1);
    usleep(100000);
    CHECK(ruya_roms_poll(ask) == 0, "it ended without the player");
    door->held = 1;
    give("ok", ID1, NULL);
    end_with(ask, ID1, "picked");
    CHECK(ruya_roms_started_or_pick("snes", &ask) == 0, "started or pick");
    UNTIL(door->on[REQUEST].calls == 2); /* what was picked before is not what it was started with */
    usleep(100000);
    give("cancelled", NULL, NULL);
    end(ask, -ECANCELED, "the player closed the card");
}

/* The console starts the program with a ROM a moment after the program asked for a pick: that ROM is the pick's
 * answer, and still the one it was started with. */
static void started_as_the_answer(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    rom(1, ID2, "snes", SHA_B, 1);
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 1);
    usleep(100000);
    held_changed(1);
    give("ok", ID1, NULL);
    end_with(ask, ID1, "the pick");
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    end_with(ask, ID1, "started, after the pick");
    /* A ROM came, but the player picked another one: that was picked. */
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 2);
    usleep(100000);
    held_changed(2);
    give("ok", ID2, NULL);
    end_with(ask, ID2, "the second pick");
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    end_with(ask, ID1, "started, after both");
}

/* A pick on a drive that is away: the program can name it and try again. */
static void a_pick_that_is_away(void)
{
    ruya_roms_ask *ask, *again;
    ruya_rom *got = (void *)1;
    const ruya_rom_info *info;
    rom(0, ID1, "snes", SHA_A, 1);
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    CHECK(!ruya_roms_ask_info(ask) && !ruya_roms_ask_info(NULL), "a ROM before there is one");
    UNTIL(door->on[REQUEST].calls == 1);
    usleep(100000);
    door->held = 1;
    says(OPEN_ROM, "unavailable", 1);
    give("ok", ID1, NULL);
    CHECK(ruya_roms_wait(ask, 20000) == -ENODEV, "it ended with %d", ruya_roms_poll(ask));
    CHECK(ruya_roms_take(ask, &got) == -ENODEV && !got, "a ROM beside an error");
    info = ruya_roms_ask_info(ask);
    CHECK(info && strcmp(info->id, ID1) == 0 && strcmp(info->title, "Title 1") == 0, "which one?");
    CHECK(ruya_roms_open(info, &again) == 0, "try again");
    ruya_roms_ask_free(ask);
    end_with(again, ID1, "tried again");
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 2);
    usleep(100000);
    give("cancelled", NULL, NULL);
    CHECK(ruya_roms_wait(ask, 20000) == -ECANCELED && !ruya_roms_ask_info(ask), "a ROM without a pick");
    ruya_roms_ask_free(ask);
    /* Picked, but the service restarts before it is open; the second time the player says no. */
    door->on[OPEN_ROM].hang = 1;
    const int opened = door->on[OPEN_ROM].calls;
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 3);
    usleep(100000);
    give("ok", ID1, NULL);
    UNTIL(door->on[OPEN_ROM].calls == opened + 1);
    restart(0);
    UNTIL(door->on[REQUEST].calls == 4);
    usleep(100000);
    give("cancelled", NULL, NULL);
    CHECK(ruya_roms_wait(ask, 20000) == -ECANCELED && !ruya_roms_ask_info(ask), "the ROM of the pick before");
    ruya_roms_ask_free(ask);
}

/* ---- Questions. */

static void one_question(void)
{
    ruya_roms_ask *ask, *other = (void *)1, *more[16];
    const char *sha1s[] = {SHA_A};
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    CHECK(ruya_roms_pick("snes", &other) == -EBUSY && !other, "a second question");
    CHECK(ruya_roms_started_or_pick("snes", &other) == -EBUSY, "a second question");
    CHECK(ruya_roms_hash("snes", sha1s, 1, &other) == -EBUSY, "a second question");
    CHECK(ruya_roms_list("snes", 1, &other) == -EBUSY, "a second question");
    for (int i = 0; i < 15; i++)
        CHECK(ruya_roms_list("snes", 0, &more[i]) == 0, "list %d", i);
    CHECK(ruya_roms_list("snes", 0, &other) == -EBUSY && !other, "a 17th ask");
    for (int i = 0; i < 15; i++)
        ruya_roms_ask_free(more[i]);
    ruya_roms_ask_free(ask);
    CHECK(ruya_roms_pick("snes", &ask) == 0, "the next question");
    UNTIL(door->on[REQUEST].calls >= 1);
    ruya_roms_ask_free(ask);
}

/* Freed at each point of a question: no card stays open, and nothing of it is left. */
static void freed(void)
{
    ruya_roms_ask *ask;
    ruya_rom *got;
    rom(0, ID1, "snes", SHA_A, 3);
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    ruya_roms_ask_free(ask); /* at once */
    usleep(200000);
    const int before = door->on[REQUEST].calls;
    CHECK(door->on[CANCEL].calls == before, "%d questions, %d withdrawn", before, door->on[CANCEL].calls);

    door->on[REQUEST].hang = 1; /* before the question has a name */
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == before + 1);
    ruya_roms_ask_free(ask);
    door->on[REQUEST].hang = 0;
    UNTIL(door->on[CANCEL].calls == before + 1);

    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick"); /* while the card is up */
    UNTIL(door->on[REQUEST].calls == before + 2);
    usleep(100000);
    ruya_roms_ask_free(ask);
    UNTIL(door->on[CANCEL].calls == before + 2);

    door->on[REQUEST].hang = 1; /* before the console says that it is busy: no card may come of it later */
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == before + 3);
    ruya_roms_ask_free(ask);
    usleep(100000);
    says(REQUEST, "busy", 1);
    door->on[REQUEST].hang = 0;
    usleep(1500000);
    CHECK(door->on[REQUEST].calls == before + 3, "a freed question was asked again");

    door->on[OPEN_ROM].hang = 1; /* while the files come */
    ask = open_id(ID1);
    UNTIL(door->on[OPEN_ROM].calls == 1);
    ruya_roms_ask_free(ask);
    door->on[OPEN_ROM].hang = 0;

    ask = open_id(ID1); /* with the ROM in it */
    CHECK(ruya_roms_wait(ask, -1) == 1, "open");
    ROM_FDS(3);
    ruya_roms_ask_free(ask);
    ROM_FDS(0);

    for (int i = 0; i < 12; i++) { /* at the moment the files come */
        const int calls = door->on[OPEN_ROM].calls;
        ask = open_id(ID1);
        UNTIL(door->on[OPEN_ROM].calls > calls);
        usleep((useconds_t)i * 60);
        ruya_roms_ask_free(ask);
    }
    got = end(open_id(ID1), 1, "after all that");
    ROM_FDS(3);
    ruya_roms_close(got);
}

/* An answer to another question, or from somebody else on the bus, is none. */
static void a_stranger_answers(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    door->held = 1;
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 1);
    usleep(100000);
    door->stranger = 1;
    give("ok", ID1, NULL);
    CHECK(ruya_roms_wait(ask, 700) == 0, "a stranger's answer was taken");
    give("ok", ID1, NULL);
    end_with(ask, ID1, "the console's answer");
}

static void hash_held(void)
{
    ruya_roms_ask *ask;
    const char *sha1s[] = {"BBBBBBBBBBBBBBBBBBBBbbbbbbbbbbbbbbbbbbbb", SHA_A, SHA_B};
    rom(0, ID1, "snes", SHA_A, 1);
    rom(1, ID3, "snes", SHA_B, 1);
    rom(2, ID2, "snes", SHA_B, 1);
    rom(3, "00000000000000000000000000000000", "psx", SHA_B, 1);
    door->held = 4;
    CHECK(ruya_roms_hash("snes", sha1s, 3, &ask) == 0, "hash");
    end_with(ask, ID2, "the first dump, the lowest id");
    CHECK(door->on[REQUEST].calls == 0, "the player was asked");
}

static void hash_asked(void)
{
    ruya_roms_ask *ask;
    const char *sha1s[] = {SHA_C, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", SHA_B, SHA_A};
    rom(0, ID1, "snes", SHA_B, 1);
    rom(1, ID2, "snes", SHA_A, 1);
    CHECK(ruya_roms_hash("snes", sha1s, 4, &ask) == 0, "hash");
    UNTIL(door->on[REQUEST].calls == 1);
    CHECK(strcmp(door->scope, "hash") == 0, "it asked for %s", door->scope);
    CHECK(door->sha1_count == 3 && strcmp(door->asked_sha1s[1], SHA_A) == 0, "%d hashes, the second %s", door->sha1_count,
          door->asked_sha1s[1]);
    usleep(100000);
    door->held = 2;
    give("ok", ID1, ID2);
    end_with(ask, ID2, "the caller's order, not the answer's");
}

/* Where the console decides, a copy that can be opened goes first; what the player picked stays picked. */
static void copies_away(void)
{
    ruya_roms_ask *ask;
    const char *sha1s[] = {SHA_A, SHA_B};
    rom(0, ID1, "snes", SHA_A, 1);
    rom(1, ID3, "snes", SHA_B, 1);
    rom(2, ID2, "snes", SHA_B, 1);
    door->roms[0].away = 1;
    door->held = 3;
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    end_with(ask, ID2, "started, with the lowest id away");
    CHECK(ruya_roms_hash("snes", sha1s, 2, &ask) == 0, "hash");
    end_with(ask, ID2, "a held copy, with the best dump away");
    door->roms[1].away = door->roms[2].away = 1;
    CHECK(ruya_roms_hash("snes", sha1s, 2, &ask) == 0, "hash");
    end_with(ask, ID1, "all away: the best dump");
    door->roms[1].away = 0;
    door->held = 0;
    CHECK(ruya_roms_hash("snes", sha1s, 2, &ask) == 0, "hash");
    UNTIL(door->on[REQUEST].calls == 1);
    usleep(100000);
    door->held = 3;
    give("ok", ID1, ID3);
    end_with(ask, ID3, "an answered hash, with the best dump away");
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 2);
    usleep(100000);
    give("ok", ID1, ID3);
    end_with(ask, ID1, "the player picked the one that is away");
}

static void bad_arguments(void)
{
    ruya_roms_ask *ask = (void *)1;
    ruya_rom_info info = info_of("../../../../etc/passwd0000000000");
    const char *many[17], *shorter[] = {SHA_A, SHA_A, "bbb"}, *longer[] = {SHA_A "a"}, *other[] = {"gaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
               *none[] = {NULL};
    for (int i = 0; i < 17; i++)
        many[i] = SHA_A;
    CHECK(ruya_roms_hash("snes", many, 17, &ask) == -EINVAL && !ask, "17 hashes");
    CHECK(ruya_roms_hash("snes", many, 0, &ask) == -EINVAL, "no hash");
    CHECK(ruya_roms_hash("snes", shorter, 3, &ask) == -EINVAL, "a short hash");
    CHECK(ruya_roms_hash("snes", longer, 1, &ask) == -EINVAL, "a long hash");
    CHECK(ruya_roms_hash("snes", other, 1, &ask) == -EINVAL, "a hash with a g");
    CHECK(ruya_roms_hash("snes", none, 1, &ask) == -EINVAL, "a NULL hash");
    CHECK(ruya_roms_pick(NULL, &ask) == -EINVAL, "no system");
    CHECK(ruya_roms_pick("", &ask) == -EINVAL, "an empty system");
    CHECK(ruya_roms_pick("SNES", &ask) == -EINVAL, "a system in capitals");
    CHECK(ruya_roms_list("held", 0, &ask) == -EINVAL, "a word of the door");
    CHECK(ruya_roms_pick("a23456789012345678901234567890123", &ask) == -EINVAL, "33 characters");
    CHECK(ruya_roms_open(&info, &ask) == -EINVAL, "no id");
    CHECK(ruya_roms_open(NULL, &ask) == -EINVAL, "no info");
    CHECK(ruya_roms_pick("snes", NULL) == -EINVAL, "no out");
    CHECK(ruya_roms_poll(NULL) == -EINVAL, "poll NULL");
    ruya_roms_ask_free(NULL);
    ruya_roms_close(NULL);
    ruya_roms_list_free(NULL, 3);
}

/* ---- Lists. */

static size_t end_list(ruya_roms_ask *ask, int want, ruya_rom_info **list)
{
    size_t count = 9;
    int r = ruya_roms_wait(ask, 60000), took;
    CHECK(r == want, "the list ended with %d, not %d", r, want);
    took = ruya_roms_take_list(ask, list, &count);
    CHECK(took == (want == 1 ? 0 : want), "take_list says %d", took);
    CHECK(took == 0 || (!*list && count == 0), "a list beside an error");
    if (took == 0) {
        ruya_rom *none = (void *)1;
        ruya_rom_info *again = (void *)1;
        size_t n;
        CHECK(ruya_roms_take_list(ask, &again, &n) == -EINVAL && !again && n == 0, "taken twice");
        CHECK(ruya_roms_take(ask, &none) == -EINVAL && !none, "a list taken as a ROM");
    }
    ruya_roms_ask_free(ask);
    return count;
}

static void lists(void)
{
    ruya_roms_ask *ask;
    ruya_rom_info *list = NULL;
    size_t count;
    CHECK(ruya_roms_list("snes", 0, &ask) == 0, "list");
    end_list(ask, -EACCES, &list);
    CHECK(door->on[REQUEST].calls == 0, "the player was asked");
    door->allowed = 1;
    CHECK(ruya_roms_list("snes", 0, &ask) == 0, "list");
    count = end_list(ask, 1, &list);
    CHECK(count == 0 && !list, "an empty list has %d", (int)count);
    door->many = 501;
    door->floods = 1; /* more than a page holds */
    CHECK(ruya_roms_list("snes", 0, &ask) == 0, "list");
    end_list(ask, -EIO, &list);
    door->floods = 0;
    door->many = 500;
    CHECK(ruya_roms_list(NULL, 0, &ask) == 0, "list");
    count = end_list(ask, 1, &list);
    CHECK(count == 500, "%d of 500", (int)count);
    ruya_roms_list_free(list, count);
    door->many = 1100;
    door->grows = 1;
    CHECK(ruya_roms_list("snes", 0, &ask) == 0, "list");
    count = end_list(ask, 1, &list);
    CHECK(count == 1100 - 0, "%d of 1100", (int)count);
    for (size_t i = 0; i < count; i++) {
        char id[40];
        snprintf(id, sizeof id, "%032x", (unsigned)i + 1);
        if (strcmp(list[i].id, id) != 0) {
            CHECK(0, "place %d has %s", (int)i, list[i].id);
            break;
        }
    }
    CHECK(count && strcmp(list[7].title, "Game 7") == 0 && !list[7].region && list[7].members == 1 && list[7].discs == 1 &&
              list[7].available == 1 && list[7].identified == 0, "a record");
    ruya_roms_list_free(list, count);
}

static void list_asks(void)
{
    ruya_roms_ask *ask;
    ruya_rom_info *list = NULL;
    size_t count;
    CHECK(ruya_roms_list("snes", 1, &ask) == 0, "list");
    UNTIL(door->on[REQUEST].calls == 1);
    CHECK(strcmp(door->scope, "system") == 0, "it asked for %s", door->scope);
    usleep(100000);
    door->allowed = 1;
    door->many = 2;
    give("ok", NULL, NULL);
    count = end_list(ask, 1, &list);
    CHECK(count == 2, "%d of 2", (int)count);
    ruya_roms_list_free(list, count);
    door->allowed = 0;
    CHECK(ruya_roms_list(NULL, 1, &ask) == 0, "list");
    UNTIL(door->on[REQUEST].calls == 2);
    CHECK(strcmp(door->scope, "all") == 0, "it asked for %s", door->scope);
    usleep(100000);
    give("ok", NULL, NULL); /* and still not allowed: no second question */
    end_list(ask, -EACCES, &list);
    CHECK(door->on[REQUEST].calls == 2, "it asked again");
    CHECK(ruya_roms_list("snes", 1, &ask) == 0, "list");
    UNTIL(door->on[REQUEST].calls == 3);
    usleep(100000);
    give("cancelled", NULL, NULL);
    end_list(ask, -ECANCELED, &list);
}

static void records_that_cannot_be(void)
{
    ruya_roms_ask *ask;
    ruya_rom *got;
    rom(0, "../../00000000000000000000000000", "snes", SHA_A, 1); /* no id */
    rom(1, ID1, "snes", SHA_A, 0);                              /* no file */
    rom(2, ID2, "snes", SHA_A, 129);                            /* too many */
    rom(3, ID3, "snes", "not a hash", 2);
    door->roms[3].header = 512; /* a set has none */
    door->held = 4;
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    got = end(ask, 1, "the one that can be");
    CHECK(got && strcmp(ruya_roms_info(got)->id, ID3) == 0, "another");
    CHECK(got && !ruya_roms_info(got)->sha1 && ruya_roms_info(got)->header == 0, "a hash that is none, or a header");
    ruya_roms_close(got);
}

/* ---- Files. */

static void a_set(void)
{
    ruya_rom *one, *two;
    const char *path = NULL, *other = NULL, *again = NULL;
    char at[PATH_MAX], want[300];
    void *data;
    size_t len;
    rom(0, ID1, "psx", SHA_A, 128);
    snprintf(door->first, sizeof door->first, "Game (1).cue");
    one = end(open_id(ID1), 1, "128 files");
    two = end(open_id(ID1), 1, "and again");
    ROM_FDS(256);
    CHECK(ruya_roms_path(one, &path) == 0 && ruya_roms_path(two, &other) == 0, "path");
    CHECK(ruya_roms_path(one, &again) == 0 && again == path, "the path changed");
    CHECK(strcmp(path, other) != 0 && folders() == 2, "both in one folder: %s", path);
    CHECK(ruya_roms_info(one)->members == 128, "members");
    CHECK(strcmp(strrchr(path, '/'), "/Game (1).cue") == 0, "the path is %s", path);
    CHECK(reads(path, "0 of " ID1), "the first file");
    for (int i = 1; i < 128; i++) {
        snprintf(at, sizeof at, "%.*s/track %d.bin", (int)(strrchr(path, '/') - path), path, i);
        snprintf(want, sizeof want, "%d of " ID1, i);
        CHECK(reads(at, want), "file %d", i);
    }
    snprintf(at, sizeof at, "%s", path);
    ruya_roms_close(one);
    CHECK(access(at, F_OK) != 0 && folders() == 1, "its folder stays");
    CHECK(reads(other, "0 of " ID1), "closing one closed the other");
    CHECK(ruya_roms_read(two, 127, 100, &data, &len) == 0 && len == 39 && memcmp(data, "127 of ", 7) == 0, "read");
    free(data);
    CHECK(ruya_roms_read(two, 127, 38, &data, &len) == -EFBIG && !data && len == 0, "larger than max");
    CHECK(strcmp(ruya_roms_member_name(two, 127), "track 127.bin") == 0 && !ruya_roms_member_name(two, 128), "names");
    CHECK(ruya_roms_fd(two, 128) == -EINVAL && fcntl(ruya_roms_fd(two, 0), F_GETFD) == FD_CLOEXEC, "fd");
    ruya_roms_close(two);
    /* A single file has its real name too. */
    rom(1, ID2, "snes", SHA_B, 1);
    snprintf(door->first, sizeof door->first, "Game.sfc");
    one = end(open_id(ID2), 1, "one file");
    CHECK(ruya_roms_path(one, &path) == 0 && strcmp(strrchr(path, '/'), "/Game.sfc") == 0, "path");
    ruya_roms_close(one);
}

static void files_that_cannot_be(void)
{
    static const char *const names[] = {"", ".", "..", "../up", "/etc/passwd", "a/b", "Game.cue"};
    char longest[300];
    rom(0, ID1, "psx", SHA_A, 2);
    for (size_t i = 0; i < sizeof names / sizeof names[0]; i++) {
        snprintf(door->name, sizeof door->name, "%s", names[i]);
        if (i == 0) /* the first file's own name */
            rom(0, ID1, "psx", SHA_A, 1), snprintf(door->first, sizeof door->first, "../x");
        end(open_id(ID1), -EIO, names[i]);
        door->first[0] = '\0';
        rom(0, ID1, "psx", SHA_A, 2);
    }
    memset(longest, 'x', sizeof longest);
    longest[256] = '\0';
    snprintf(door->name, sizeof door->name, "%s", longest);
    end(open_id(ID1), -EIO, "256 characters");
    door->name[0] = '\0';
    rom(0, ID1, "psx", SHA_A, 129);
    end(open_id(ID1), -EIO, "129 files");
    rom(0, ID1, "psx", SHA_A, 0);
    end(open_id(ID1), -EIO, "no file");
    rom(0, ID1, "psx", SHA_A, 1);
    door->pipe = 1;
    end(open_id(ID1), -EIO, "a pipe");
    door->pipe = 0;
    end_with(open_id(ID1), ID1, "a file");
}

/* Long waits in a few seconds: with `fast` each wait of the library's thread is a hundredth of
 * what it asked for, and its clock goes on by the rest. */
static atomic_int fast;
static atomic_llong ahead_ms;
static atomic_int bus_fd; /* the library's connection, from its last wait */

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

/* With `arriving` 1 the library's thread stops at the next file of an answer (then it is 2) until this is 0. */
static atomic_int arriving;

int __real_fstat(int fd, struct stat *st);
int __wrap_fstat(int fd, struct stat *st);
int __wrap_fstat(int fd, struct stat *st)
{
    if (arriving == 1)
        arriving = 2;
    while (arriving)
        usleep(1000);
    return __real_fstat(fd, st);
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

/* An answer with too many files ends the connection. */
static void lose_the_connection(void)
{
    rom(7, ID3, "psx", SHA_C, 128);
    const struct rlimit before = room_for(40);
    end(open_id(ID3), -EMFILE, "the answer that ends the connection");
    setrlimit(RLIMIT_NOFILE, &before);
}

/* The service restarts before the connection is back: it is another one, and it knows of no question. */
static void restart_while_the_connection_is_lost(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 1);
    usleep(100000);
    door->do_restart = 1;
    lose_the_connection();
    UNTIL(door->on[REQUEST].calls == 2);
    CHECK(!door->do_restart, "it did not restart");
    CHECK(door->on[CANCEL].calls == 0, "a question that the service forgot was withdrawn");
    usleep(100000);
    door->held = 1;
    give("ok", ID1, NULL);
    end_with(ask, ID1, "a restart while the connection was lost");
}

/* The service took the request, but the name of its question was lost: the question cannot be withdrawn, and the
 * console is busy with it until the player answers. */
static void the_answer_to_a_request_is_lost(void)
{
    ruya_roms_ask *ask;
    door->on[REQUEST].hang = 1;
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 1);
    lose_the_connection();
    UNTIL(door->on[REQUEST].calls == 2);
    fast = 1;
    door->on[REQUEST].hang = 0; /* the first gets its answer, which reaches nobody */
    end(ask, -EBUSY, "the console has the lost question");
    fast = 0;
    CHECK(ahead_ms > 10000 && ahead_ms < 16000, "it waited %lld ms", (long long)ahead_ms);
    CHECK(door->on[CANCEL].calls == 0, "a question without a name was withdrawn");
    give("cancelled", NULL, NULL);
    CHECK(ruya_roms_pick("snes", &ask) == 0, "the next question");
    CHECK(ruya_roms_wait(ask, 1500) == 0, "the next question ended with %d", ruya_roms_poll(ask));
    give("cancelled", NULL, NULL);
    end(ask, -ECANCELED, "the next question");
}

static void too_many_files_open(void)
{
    struct rlimit before;
    ruya_roms_ask *question, *ask, *list;
    rom(0, ID1, "psx", SHA_A, 128);
    rom(1, ID2, "psx", SHA_B, 1);
    end_with(open_id(ID2), ID2, "before");
    before = room_for(40);
    CHECK(ruya_roms_pick("psx", &question) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 1);
    usleep(100000);
    end(open_id(ID1), -EMFILE, "128 files with room for 40");
    end_with(open_id(ID2), ID2, "the next one");
    /* The console still has the question of the lost connection: it is withdrawn, then asked anew. */
    UNTIL(door->on[REQUEST].calls == 2);
    CHECK(door->withdrawn == 1, "%d questions withdrawn", door->withdrawn);
    usleep(100000);
    door->held = 2;
    give("ok", ID2, NULL);
    end_with(question, ID2, "the question");
    CHECK(door->on[REQUEST].calls == 2, "asked %d times", door->on[REQUEST].calls);
    /* Two at once: each is asked again alone, and only the one that is too big ends so. A list beside them is asked
     * for again. The door waits longer than the pace holds a call back, so two that may go together do. */
    const int opened = door->on[OPEN_ROM].calls;
    const int *beside = door->on[OPEN_ROM].beside + opened;
    door->on[OPEN_ROM].slow_ms = 1500;
    door->on[LIST_ROMS].hang = 1;
    ask = open_id(ID1);
    question = open_id(ID2);
    CHECK(ruya_roms_list(NULL, 0, &list) == 0, "list");
    end(ask, -EMFILE, "128 files, beside another");
    end_with(question, ID2, "the other");
    CHECK(door->on[OPEN_ROM].calls == opened + 4, "asked %d times", door->on[OPEN_ROM].calls - opened);
    CHECK(beside[0] == 0 && beside[1] == 1, "the two did not go together");
    CHECK(beside[2] == 0 && beside[3] == 0, "after the loss they went together again");
    door->on[OPEN_ROM].slow_ms = 0;
    door->on[LIST_ROMS].hang = 0;
    CHECK(ruya_roms_wait(list, 20000) == -EACCES, "the list beside them ended with %d", ruya_roms_poll(list));
    ruya_roms_ask_free(list);
    setrlimit(RLIMIT_NOFILE, &before);
    end_with(open_id(ID1), ID1, "with room again");
}

/* The one that is too big is freed on its way: its answer still ends the connection, and the other is not to blame. */
static void a_freed_one_was_too_big(void)
{
    ruya_roms_ask *big, *ask;
    rom(0, ID1, "psx", SHA_A, 128);
    rom(1, ID2, "psx", SHA_B, 1);
    end_with(open_id(ID2), ID2, "before");
    const struct rlimit before = room_for(40);
    door->on[OPEN_ROM].slow_ms = 1500;
    big = open_id(ID1);
    ask = open_id(ID2);
    UNTIL(door->on[OPEN_ROM].calls == 3);
    ruya_roms_ask_free(big);
    end_with(ask, ID2, "beside a freed one that was too big");
    CHECK(door->on[OPEN_ROM].calls == 4, "asked %d times: the connection was not lost", door->on[OPEN_ROM].calls);
    setrlimit(RLIMIT_NOFILE, &before);
}

/* One that must go alone comes back from "busy" while a new one is on its way: it waits for that one. */
static void alone_beside_a_new_one(void)
{
    ruya_roms_ask *big, *ask, *third;
    const int *beside = door->on[OPEN_ROM].beside;
    rom(0, ID1, "psx", SHA_A, 128);
    rom(1, ID2, "psx", SHA_B, 1);
    rom(2, ID3, "psx", SHA_C, 1);
    const struct rlimit before = room_for(40);
    door->on[OPEN_ROM].slow_ms = 1500;
    big = open_id(ID1);
    ask = open_id(ID2);
    UNTIL(door->on[OPEN_ROM].calls == 3);
    door->on[OPEN_ROM].slow_ms = 400; /* less than the pause after "busy", and two of them are more */
    says(OPEN_ROM, "busy", 1);
    third = open_id(ID3);
    end_with(ask, ID2, "the small one");
    end_with(third, ID3, "the new one");
    end(big, -EMFILE, "the big one");
    CHECK(door->on[OPEN_ROM].calls == 6, "asked %d times", door->on[OPEN_ROM].calls);
    CHECK(beside[1] == 1, "the two did not go together");
    for (int i = 2; i < 6; i++)
        CHECK(beside[i] == 0, "call %d went beside another", i + 1);
    setrlimit(RLIMIT_NOFILE, &before);
}

/* A call whose answer is lost with the connection is sent again twice, and no more. */
static void lost_for_ever(void)
{
    ruya_roms_ask *ask;
    door->on[LIST_ROMS].hang = 1;
    CHECK(ruya_roms_list("snes", 0, &ask) == 0, "list");
    for (int i = 0; i < 3; i++) {
        UNTIL(door->on[LIST_ROMS].calls == i + 1);
        CHECK(ruya_roms_poll(ask) == 0, "it ended after %d losses", i);
        lose_the_connection();
    }
    CHECK(ruya_roms_wait(ask, 5000) == -EIO, "after three losses: %d", ruya_roms_poll(ask));
    CHECK(door->on[LIST_ROMS].calls == 3, "asked %d times", door->on[LIST_ROMS].calls);
    ruya_roms_ask_free(ask);
}

/* The connection dies after the thread looked at it and before it sends. */
static void a_send_into_a_dead_connection(void)
{
    rom(0, ID1, "snes", SHA_A, 1);
    end_with(open_id(ID1), ID1, "before");
    cut = 1;
    end_with(open_id(ID1), ID1, "sent as the connection died");
    CHECK(!cut, "the connection was not cut");
}

/* Freed while its ROM is being read out of the answer: nobody takes it, and no fd is left (run_test looks). */
static void freed_as_it_arrives(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    arriving = 1;
    ask = open_id(ID1);
    UNTIL(arriving == 2);
    ruya_roms_ask_free(ask);
    arriving = 0;
    end_with(open_id(ID1), ID1, "the next one");
}

static void no_fd_free(void)
{
    struct rlimit before, low;
    rom(0, ID1, "snes", SHA_A, 1);
    getrlimit(RLIMIT_NOFILE, &before);
    low = before;
    low.rlim_cur = 3;
    setrlimit(RLIMIT_NOFILE, &low);
    end(open_id(ID1), -EMFILE, "no fd for the thread");
    low.rlim_cur = 5;
    setrlimit(RLIMIT_NOFILE, &low);
    end(open_id(ID1), -EMFILE, "no fd for the bus");
    setrlimit(RLIMIT_NOFILE, &before);
    end_with(open_id(ID1), ID1, "with room again");
}

/* ---- Time. */

/* Frozen for longer than the longest deadline, with the answer waiting: the answer wins. */
static void frozen(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    door->on[OPEN_ROM].hang = 1;
    ask = open_id(ID1);
    UNTIL(door->on[OPEN_ROM].calls == 1);
    door->stop_ms = 31000;
    door->on[OPEN_ROM].hang = 0;
    end_with(ask, ID1, "the answer that came while we were frozen");
}

/* Frozen without an answer: the time we did not run does not count. */
static void frozen_time_does_not_count(void)
{
    ruya_roms_ask *ask;
    int64_t begin = ms_now();
    rom(0, ID1, "snes", SHA_A, 1);
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    UNTIL(door->on[LIST_ROMS].calls == 1);
    usleep(500000);
    door->on[OPEN_ROM].hang = 1;
    ruya_roms_ask *other = open_id(ID1);
    UNTIL(door->on[OPEN_ROM].calls == 1);
    door->stop_ms = 9000;
    door->on[OPEN_ROM].hang = 0;
    end_with(other, ID1, "after the freeze");
    CHECK(ruya_roms_wait(ask, 500) == 0, "8 s were over while we were frozen");
    held_changed(1);
    end_with(ask, ID1, "the console's word after the freeze");
    CHECK(ms_now() - begin > 9000, "it was not frozen");
}

/* Frozen at any point of the thread's loop: a question of 11 minutes outlives thirty freezes of 11 minutes and more. */
static void frozen_anywhere(void)
{
    ruya_roms_ask *ask;
    rom(0, ID1, "snes", SHA_A, 1);
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 1);
    usleep(100000);
    for (int n = 1; n <= 30; n++) {
        freeze_at = n;
        while (freeze_at > 0)
            held_changed(0); /* a signal that means nothing to a pick: the loop goes round */
        held_changed(0);
        CHECK(ruya_roms_wait(ask, 20) == 0, "frozen %s (the %d. point): it ended with %d", froze_at, n, ruya_roms_poll(ask));
        if (ruya_roms_poll(ask) != 0) {
            ruya_roms_ask_free(ask);
            return;
        }
    }
    door->held = 1;
    give("ok", ID1, NULL);
    end_with(ask, ID1, "after thirty freezes");
}

/* A thread that is always late is not frozen: its deadlines end. */
static void late_is_not_frozen(void)
{
    ruya_roms_ask *ask;
    const int64_t begin = ms_now();
    busy_ms = 5000;
    CHECK(ruya_roms_started("snes", &ask) == 0, "started");
    end(ask, -ENOENT, "5 s of work in each round");
    busy_ms = 0;
    CHECK(ms_now() - begin < 12000, "8 s took %d ms", (int)(ms_now() - begin));
}

static void the_player_never_answers(void)
{
    ruya_roms_ask *ask;
    CHECK(ruya_roms_pick("snes", &ask) == 0, "pick");
    UNTIL(door->on[REQUEST].calls == 1);
    fast = 1;
    CHECK(ruya_roms_wait(ask, 60000) == -EIO, "no end");
    fast = 0;
    CHECK(ahead_ms > 640000 && ahead_ms < 680000, "it waited %lld ms", (long long)ahead_ms);
    UNTIL(door->on[CANCEL].calls == 1);
    ruya_roms_ask_free(ask);
}

/* A door that never comes to a last page. */
static void a_list_without_an_end(void)
{
    ruya_roms_ask *ask;
    ruya_rom_info *list = NULL;
    door->allowed = 1;
    door->many = INT_MAX;
    fast = 1; /* the calls are 0.7 s apart */
    CHECK(ruya_roms_list(NULL, 0, &ask) == 0, "list");
    end_list(ask, -EIO, &list);
    fast = 0;
    CHECK(door->on[LIST_ROMS].calls == 200, "%d pages", door->on[LIST_ROMS].calls);
}

/* SIGTERM is for the game's threads: the library's would take it from a game that waits for it. */
static void signals_stay_with_the_game(void)
{
    ruya_roms_ask *ask;
    struct dirent *e;
    int found = 0;
    DIR *d;
    CHECK(ruya_roms_started(NULL, &ask) == 0, "started");
    ruya_roms_wait(ask, 200);
    d = opendir("/proc/self/task");
    while (d && (e = readdir(d))) {
        char name[300], line[200];
        unsigned long long blocked = 0;
        int ours = 0;
        FILE *f;
        snprintf(name, sizeof name, "/proc/self/task/%s/status", e->d_name);
        f = e->d_name[0] == '.' ? NULL : fopen(name, "r");
        while (f && fgets(line, sizeof line, f)) {
            ours |= strcmp(line, "Name:\truya\n") == 0;
            sscanf(line, "SigBlk: %llx", &blocked);
        }
        if (f)
            fclose(f);
        if (ours)
            CHECK((blocked >> (SIGTERM - 1)) & 1, "the library's thread takes signals: %llx", blocked);
        else if (atoi(e->d_name) == getpid()) /* not a sanitizer's */
            CHECK(!((blocked >> (SIGTERM - 1)) & 1), "the game's thread takes none any more: %llx", blocked);
        found += ours;
    }
    if (d)
        closedir(d);
    CHECK(found == 1, "%d threads of the library", found);
    ruya_roms_ask_free(ask);
}

static void poll_is_quick(void)
{
    ruya_roms_ask *ask;
    int slow = 0;
    door->on[OPEN_ROM].hang = 1;
    ask = open_id(ID1);
    for (int i = 0; i < 2000; i++) {
        struct timespec a, b;
        clock_gettime(CLOCK_MONOTONIC, &a);
        int r = ruya_roms_poll(ask);
        clock_gettime(CLOCK_MONOTONIC, &b);
        CHECK(r == 0, "poll says %d", r);
        slow += (b.tv_sec - a.tv_sec) * 1000000000 + b.tv_nsec - a.tv_nsec > 1000000;
        usleep(1000);
    }
    CHECK(slow <= 20, "%d of 2000 polls took longer than 1 ms", slow); /* the PC is busy: some are its fault */
    int64_t begin = ms_now();
    CHECK(ruya_roms_wait(ask, 200) == 0, "wait");
    CHECK(ms_now() - begin >= 199 && ms_now() - begin < 1000, "200 ms took %d", (int)(ms_now() - begin));
    ruya_roms_ask_free(ask);
}

static void in_a_child(void)
{
    ruya_roms_ask *ask, *other = (void *)1;
    ruya_rom *open;
    const char *path;
    int status = 0;
    rom(0, ID1, "snes", SHA_A, 1);
    open = end(open_id(ID1), 1, "open");
    CHECK(ruya_roms_path(open, &path) == 0, "path");
    ask = open_id(ID1);
    CHECK(ruya_roms_wait(ask, -1) == 1, "open");
    if (fork() == 0) {
        failed = 0;
        CHECK(ruya_roms_pick("snes", &other) == -ECHILD && !other, "pick in a child");
        CHECK(ruya_roms_poll(ask) == -ECHILD, "poll in a child");
        ruya_roms_ask_free(ask);
        ruya_roms_close(open);
        _exit(failed != 0);
    }
    wait(&status);
    CHECK(status == 0, "in the child");
    CHECK(reads(path, "0 of " ID1), "the child took the folder away");
    ruya_roms_ask_free(ask);
    ruya_roms_close(open);
}

/* ---- The runner. */

static const struct test {
    const char *name;
    void (*run)(void);
    int come; /* the service is there from the start */
} tests[] = {
#define TEST(name) {#name, name, 1}
    {"frozen", frozen, 1}, /* the longest first */
    TEST(no_answer), TEST(busy_for_ever), TEST(frozen_time_does_not_count), TEST(frozen_anywhere), TEST(late_is_not_frozen),
    TEST(the_service_stays_away), TEST(started_never),
    TEST(freed), TEST(words_of_list), TEST(words_of_request), TEST(words_of_open), TEST(words_of_the_answer),
    TEST(busy_then_ok), TEST(pace), TEST(without_libsystemd), TEST(without_a_bus), TEST(a_bus_that_hangs_up), TEST(in_a_plugin), {"without_the_service", without_the_service, 0},
    {"the_service_comes", the_service_comes, 0}, TEST(restart_in_the_list), TEST(restart_in_the_question),
    TEST(restart_in_the_opening), TEST(restart_for_ever), TEST(started_before), TEST(started_meanwhile),
    TEST(started_in_the_gap), TEST(started_beside_the_question), TEST(picked_is_not_started), TEST(started_as_the_answer), TEST(a_pick_that_is_away), TEST(one_question),
    TEST(a_stranger_answers), TEST(hash_held), TEST(hash_asked), TEST(bad_arguments), TEST(lists), TEST(list_asks),
    TEST(records_that_cannot_be), TEST(a_set), TEST(files_that_cannot_be), TEST(too_many_files_open),
    TEST(restart_while_the_connection_is_lost), TEST(the_answer_to_a_request_is_lost),
    TEST(a_freed_one_was_too_big), TEST(alone_beside_a_new_one), TEST(lost_for_ever), TEST(a_send_into_a_dead_connection),
    TEST(freed_as_it_arrives), TEST(copies_away), TEST(no_fd_free),
    TEST(the_player_never_answers), TEST(a_list_without_an_end), TEST(signals_stay_with_the_game), TEST(poll_is_quick), TEST(in_a_child),
};
#define TESTS (sizeof tests / sizeof tests[0])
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
    ROM_FDS(0);
    CHECK(folders() == 0, "%d folders are left", folders());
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

static char **only;

static void run_all(const char *in)
{
    pid_t pids[TESTS] = {0};
    size_t next = 0;
    int now = 0, ran = 0, bad = 0;
    while (next < TESTS || now > 0) {
        int status;
        pid_t pid;
        if (next < TESTS && now < BESIDE) {
            if (asked_for(tests[next].name, only)) {
                if ((pids[next] = fork()) == 0)
                    run_test(&tests[next], in);
                now++;
                ran++;
            }
            next++;
            continue;
        }
        pid = wait(&status);
        for (size_t i = 0; i < TESTS; i++)
            if (pids[i] == pid && pid > 0) {
                now--;
                if (status != 0) {
                    bad++;
                    fprintf(stderr, "test-roms: FAILED: %s (%s %d)\n", tests[i].name, WIFSIGNALED(status) ? "signal" : "exit",
                            WIFSIGNALED(status) ? WTERMSIG(status) : WEXITSTATUS(status));
                }
            }
    }
    if (bad || !ran) {
        fprintf(stderr, "test-roms: %d of %d cases FAILED\n", bad, ran);
        exit(1);
    }
    printf("test-roms: ok (%d cases)\n", ran);
}

int main(int argc, char **argv)
{
    (void)argc;
    only = argv + 1;
    return in_temp_folder("roms", run_all);
}
