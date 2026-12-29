/* SPDX-License-Identifier: CC0-1.0 */
/*
 * ruya-lifecycle against a door that says what the test tells it to (fake-door.h). Each case runs in a process of its
 * own, on a bus of its own (door-cases.h). What ruya-bus does for every part, test-roms.c shows.
 *
 *     test-lifecycle [<case>...]     all of them, or those named
 */
#define _GNU_SOURCE
#include "door-cases.h"
#include "ruya-bus.h"
#include "ruya-lifecycle.h"

/* ---- Helpers. */

static ruya_lifecycle life; /* the game's */
#define REGISTERS door->on[REGISTER].calls
#define DONES door->on[SAVE_DONE].calls

/* What a game does, once per frame. */
static int frame(void)
{
    const ruya_lifecycle before = life;
    const int r = ruya_lifecycle_update(&life);
    CHECK(r == (life.stopping != before.stopping || life.background != before.background || life.resumes != before.resumes),
          "update says %d", r);
    CHECK(life.ms_left >= 0 && (life.stopping || !life.ms_left) && life.stopping >= before.stopping, "stopping %d, %d ms left",
          life.stopping, life.ms_left);
    CHECK(!before.stopping || life.ms_left <= before.ms_left, "%d ms left, then %d", before.ms_left, life.ms_left);
    for (size_t i = 0; i < sizeof life.reserved; i++)
        CHECK(!life.reserved[i], "reserved");
    return r;
}

#define FRAMES_UNTIL(condition) UNTIL((frame(), (condition)))

static void tell(atomic_int *what)
{
    *what = 1;
    UNTIL(!*what);
}

/* The door sends its signals to the connection that called last: here after its Register. */
static void playing(void)
{
    FRAMES_UNTIL(REGISTERS == 1);
}

static void close_app(int ms)
{
    door->stopping_ms = ms;
    tell(&door->do_stopping);
}

/* The console stops a game that runs, and the game has seen it. */
static void stopped(void)
{
    playing();
    close_app(5000);
    FRAMES_UNTIL(life.stopping);
    CHECK(life.ms_left > 4000 && life.ms_left <= 5000, "%d ms left", life.ms_left);
}

/* ruya_lifecycle_saved, and how long it took. */
static int say_saved(void)
{
    const int64_t begin = ms_now();
    CHECK(ruya_lifecycle_saved() == 0, "saved");
    return (int)(ms_now() - begin);
}

/* A while in which nothing is new. */
static void quiet(int ms, const char *what)
{
    const int64_t begin = ms_now();
    while (ms_now() - begin < ms) {
        CHECK(frame() == 0, "%s: something is new", what);
        usleep(5000);
    }
}

/* ---- Pauses. */

static void back_from_a_pause(void)
{
    ruya_lifecycle late = {0};
    playing();
    quiet(300, "nothing happened");
    door->frozen_ms = 5000000000;
    tell(&door->do_resume);
    FRAMES_UNTIL(life.resumes == 1);
    CHECK(life.paused_ms == 5000000000 && !life.background && !life.stopping, "%lld ms", (long long)life.paused_ms);
    door->frozen_ms = 5000000000; /* as long again: still another pause */
    tell(&door->do_resume);
    FRAMES_UNTIL(life.resumes == 2);
    CHECK(ruya_lifecycle_update(&late) == 1 && memcmp(&late, &life, sizeof late) == 0, "a second struct");
    CHECK(REGISTERS == 1, "registered %d times", REGISTERS);
}

static void behind_home(void)
{
    playing();
    tell(&door->do_background);
    FRAMES_UNTIL(life.background);
    CHECK(!life.resumes, "it came back");
    door->frozen_ms = 700;
    tell(&door->do_resume);
    FRAMES_UNTIL(life.resumes == 1);
    CHECK(!life.background && life.paused_ms == 700, "background %d, %lld ms", life.background, (long long)life.paused_ms);
}

/* The service restarts while the game is behind Home: its Resume may be lost, so the game runs as usual. */
static void behind_home_at_a_restart(void)
{
    playing();
    tell(&door->do_background);
    FRAMES_UNTIL(life.background);
    restart(200);
    FRAMES_UNTIL(!life.background && REGISTERS == 2);
    CHECK(!life.resumes, "it came back");
    tell(&door->do_background); /* the new one is heard */
    FRAMES_UNTIL(life.background);
    shutdown(bus_fd, SHUT_RDWR);
    FRAMES_UNTIL(!life.background && REGISTERS == 3);
}

/* Somebody else on the bus sends the same signal. */
static void a_stranger(void)
{
    playing();
    door->stranger = 1;
    close_app(5000);
    quiet(500, "a stranger's Stopping");
}

/* ---- Stopping. */

static void saved_in_time(void)
{
    stopped();
    CHECK(DONES == 0, "SaveDone by itself");
    quiet(300, "one Stopping");
    CHECK(life.ms_left < 4900, "%d ms left: it does not count", life.ms_left);
    CHECK(DONES == 0, "SaveDone by itself");
    door->on[SAVE_DONE].slow_ms = 100;
    const int ms = say_saved();
    CHECK(DONES == 1 && ms >= 80 && ms < 900, "%d SaveDones, after %d ms", DONES, ms);
    CHECK(say_saved() < 50, "the second one waited");
    usleep(300000);
    CHECK(DONES == 1 && life.stopping, "%d SaveDones", DONES);
}

/* The time ends at 0, and a late answer is still given. */
static void saved_late(void)
{
    playing();
    close_app(600);
    FRAMES_UNTIL(life.stopping);
    CHECK(life.ms_left <= 600, "%d ms left", life.ms_left);
    FRAMES_UNTIL(!life.ms_left);
    quiet(300, "after the end");
    say_saved();
    CHECK(DONES == 1, "%d SaveDones", DONES);
}

/* "Saved" without a stop, or one that crosses with it: the save may be an old one. */
static void saved_too_early(void)
{
    playing();
    say_saved();
    usleep(200000);
    CHECK(DONES == 0, "SaveDone without a stop");
    close_app(5000);
    usleep(300000); /* the library knows of it, the game does not */
    say_saved();
    usleep(200000);
    CHECK(DONES == 0, "an old save answered for a stop");
    FRAMES_UNTIL(life.stopping);
    say_saved();
    CHECK(DONES == 1, "%d SaveDones", DONES);
}

/* The same stop, however often it is said. */
static void stopped_twice(void)
{
    stopped();
    usleep(500000);
    frame();
    const int left = life.ms_left;
    close_app(60000);
    quiet(300, "the second Stopping");
    CHECK(life.ms_left <= left, "%d ms left, then %d", left, life.ms_left);
    say_saved();
    CHECK(DONES == 1, "%d SaveDones", DONES);
    close_app(5000); /* the game has saved, and nobody asks it again */
    UNTIL(DONES == 2);
    quiet(300, "the third Stopping");
    CHECK(DONES == 2, "%d SaveDones", DONES);
}

static void frozen_while_it_saves(void)
{
    stopped();
    const int left = life.ms_left;
    freeze_at = 1;
    UNTIL(froze_at);
    usleep(300000);
    frame();
    CHECK(life.ms_left > left - 1500 && life.ms_left < left, "%d ms left, then %d", left, life.ms_left);
    say_saved();
    CHECK(DONES == 1, "%d SaveDones", DONES);
}

/* The console never answers SaveDone: the game goes on. */
static void no_answer_to_saved(void)
{
    stopped();
    door->on[SAVE_DONE].hang = 1;
    const int ms = say_saved();
    CHECK(ms > 900 && ms < 1500, "it waited %d ms", ms);
    CHECK(DONES == 1, "%d SaveDones", DONES);
}

static void refused_to_save(void)
{
    stopped();
    says(SAVE_DONE, "not-allowed", 1);
    CHECK(say_saved() < 500 && DONES == 1, "%d SaveDones", DONES);
}

/* The library's own pace is used up by other calls: SaveDone goes out all the same. */
static void answered(void *arg, int err, sd_bus_message *m)
{
    (void)arg, (void)err, (void)m;
}

static void ask_for_players(void *unused)
{
    static ruya_bus_call calls[9];
    (void)unused;
    for (int i = 0; i < 9; i++) {
        calls[i] = (ruya_bus_call){
            .interface = "org.ruyaos.Platform1.Players", .member = "GetPlayers", .answered = answered};
        ruya_bus_ask(&calls[i]);
    }
}

static void saved_past_the_pace(void)
{
    static ruya_bus_step step;
    stopped();
    ruya_bus_post(&step, ask_for_players, NULL);
    UNTIL(door->on[GET_PLAYERS].calls >= 5);
    const int ms = say_saved();
    CHECK(DONES == 1 && ms < 300 && door->on[GET_PLAYERS].calls < 9, "%d SaveDones after %d ms, %d other calls", DONES, ms,
          door->on[GET_PLAYERS].calls);
}

/* ---- The service goes and comes in the middle of a stop. */

static void a_restart_before_saved(void)
{
    stopped();
    restart(100);
    FRAMES_UNTIL(REGISTERS == 2);
    CHECK(life.stopping, "the stop is forgotten");
    CHECK(say_saved() < 50, "it waited for a service that knows of no stop");
    CHECK(DONES == 0, "%d SaveDones", DONES);
    close_app(5000); /* the new one asks too */
    UNTIL(DONES == 1);
}

static void *restart_soon(void *unused)
{
    UNTIL(DONES == 1);
    restart(100);
    return unused;
}

static void a_restart_during_saved(void)
{
    pthread_t thread;
    stopped();
    door->on[SAVE_DONE].hang = 1;
    pthread_create(&thread, NULL, restart_soon, NULL);
    const int ms = say_saved();
    CHECK(ms < 900, "it waited %d ms for an answer that cannot come", ms);
    pthread_join(thread, NULL);
    FRAMES_UNTIL(REGISTERS == 2);
}

/* The connection dies: Close app may still come, on the next one. */
static void a_lost_connection(void)
{
    playing();
    shutdown(bus_fd, SHUT_RDWR);
    FRAMES_UNTIL(REGISTERS == 2);
    close_app(5000);
    FRAMES_UNTIL(life.stopping);
    say_saved();
    CHECK(DONES == 1, "%d SaveDones", DONES);
}

/* ---- Registering. */

static void not_allowed_then_allowed(void)
{
    const int64_t *at = door->on[REGISTER].at;
    says(REGISTER, "not-allowed", 2);
    FRAMES_UNTIL(REGISTERS == 3);
    CHECK(at[1] - at[0] > 900 && at[2] - at[1] > 1900, "asked again after %d and %d ms", (int)(at[1] - at[0]), (int)(at[2] - at[1]));
    close_app(5000);
    FRAMES_UNTIL(life.stopping);
}

/* Another service may say something else, so it is asked at the first pace again. */
static void not_allowed_at_a_restart(void)
{
    const int64_t *at = door->on[REGISTER].at;
    says(REGISTER, "not-allowed", -1);
    FRAMES_UNTIL(REGISTERS == 3); /* the next one is 4 s away */
    restart(0);
    FRAMES_UNTIL(REGISTERS == 5);
    CHECK(at[4] - at[3] > 900 && at[4] - at[3] < 1900, "asked again after %d ms", (int)(at[4] - at[3]));
}

/* The longest pause between two asks is 30 s: 1, 2, 4, 8, 16, 30, 30... */
static void never_allowed(void)
{
    says(REGISTER, "not-allowed", -1);
    fast = 1;
    FRAMES_UNTIL(ahead_ms > 200000);
    fast = 0;
    CHECK(REGISTERS >= 9 && REGISTERS <= 12, "asked %d times", REGISTERS);
    CHECK(!life.stopping && !life.resumes && !life.background, "something happened");
}

static void it_is_over(const char *what, int calls)
{
    FRAMES_UNTIL(REGISTERS == calls);
    fast = 1;
    quiet(1000, what); /* more than a minute, if the library waited for anything */
    fast = 0;
    CHECK(REGISTERS == calls, "%s: asked %d times", what, REGISTERS);
}

static void no_permission(void)
{
    says(REGISTER, "!AccessDenied", 1);
    it_is_over("no permission", 1);
}

static void not_an_app(void)
{
    says(REGISTER, "not-an-app", 1);
    it_is_over("not an app", 1);
    restart(0); /* another service may say something else */
    FRAMES_UNTIL(REGISTERS == 2);
}

/* A console from before this interface. */
static void no_interface(void)
{
    says(REGISTER, "!UnknownInterface", 1);
    it_is_over("no interface", 1);
}

/* The service is back, but not ready yet: a game that was registered asks again. */
static void a_restart_without_the_interface(void)
{
    playing();
    says(REGISTER, "!UnknownObject", 1);
    restart(0);
    FRAMES_UNTIL(REGISTERS == 3);
}

static void without_the_service(void)
{
    it_is_over("no service", 0);
    door->do_come = 1;
    FRAMES_UNTIL(REGISTERS == 1);
    close_app(5000);
    FRAMES_UNTIL(life.stopping);
}

static void without_libsystemd(void)
{
    no_library = 1;
    it_is_over("no libsystemd", 0);
    CHECK(say_saved() < 50, "it waited");
}

static void a_bus_that_hangs_up(void)
{
    slam_here();
    it_is_over("a bus that hangs up", 0);
}

/* Nothing to do: the thread sleeps without a limit, also after the end of the time. */
static void it_sleeps(void)
{
    playing();
    UNTIL(bus_wait == -1);
    const int waits = bus_waits;
    quiet(2000, "nothing happened");
    CHECK(bus_waits == waits, "it woke up %d times", bus_waits - waits);
    close_app(300);
    FRAMES_UNTIL(life.stopping && !life.ms_left);
    UNTIL(bus_wait == -1);
}

/* ---- SIGTERM. */

static void sigterm_alone(void)
{
    CHECK(ruya_lifecycle_catch_sigterm() == 0 && ruya_lifecycle_catch_sigterm() == 0, "catch");
    says(REGISTER, "not-allowed", -1); /* the player turned the events off */
    playing();
    raise(SIGTERM);
    CHECK(frame() == 1 && life.stopping && life.ms_left == 5000, "stopping %d, %d ms left", life.stopping, life.ms_left);
    quiet(500, "one SIGTERM");
    CHECK(life.ms_left < 4800 && life.ms_left > 3500, "%d ms left: it does not count", life.ms_left);
    raise(SIGTERM);
    quiet(200, "the second SIGTERM");
    CHECK(say_saved() < 50 && DONES == 0, "it told the console of a stop that it does not know");
}

static void sigterm_after_stopping(void)
{
    ruya_lifecycle_catch_sigterm();
    playing();
    close_app(1000);
    FRAMES_UNTIL(life.stopping);
    FRAMES_UNTIL(!life.ms_left);
    raise(SIGTERM);
    quiet(500, "the SIGTERM of the same stop");
    CHECK(!life.ms_left, "%d ms left: the time began anew", life.ms_left);
    say_saved();
    CHECK(DONES == 1, "%d SaveDones", DONES);
}

static void stopping_after_sigterm(void)
{
    ruya_lifecycle_catch_sigterm();
    playing();
    raise(SIGTERM);
    CHECK(frame() == 1, "no stop");
    usleep(500000);
    close_app(60000);
    quiet(300, "the Stopping of the same stop");
    CHECK(life.ms_left < 4800, "%d ms left: the time began anew", life.ms_left);
    say_saved();
    CHECK(DONES == 1, "%d SaveDones", DONES);
}

static volatile sig_atomic_t theirs;
static void their_handler(int unused)
{
    (void)unused;
    theirs = 1;
    ruya_lifecycle_sigterm();
}

static void a_handler_of_the_game(void)
{
    struct sigaction after;
    signal(SIGTERM, their_handler);
    CHECK(ruya_lifecycle_catch_sigterm() == -EBUSY, "it took the handler over");
    sigaction(SIGTERM, NULL, &after);
    CHECK(after.sa_handler == their_handler, "another handler");
    playing();
    raise(SIGTERM);
    CHECK(theirs && frame() == 1 && life.stopping, "their handler told us nothing");
    signal(SIGTERM, SIG_IGN);
    CHECK(ruya_lifecycle_catch_sigterm() == -EBUSY, "the game ignores it on purpose");
}

/* Nobody asked for it: a SIGTERM does what it always did. */
static void sigterm_not_asked_for(void)
{
    int status = 0;
    const pid_t child = fork(); /* before the library's thread: it has one of its own */
    if (child == 0) {
        playing();
        raise(SIGTERM);
        _exit(0);
    }
    waitpid(child, &status, 0);
    CHECK(WIFSIGNALED(status) && WTERMSIG(status) == SIGTERM, "status %x", status);
}

/* ---- The game's threads. */

static void no_fd_for_the_thread(void)
{
    const struct rlimit before = room_for(3);
    struct sigaction after;
    CHECK(ruya_lifecycle_catch_sigterm() < 0, "no thread, and it caught the signal");
    sigaction(SIGTERM, NULL, &after);
    CHECK(after.sa_handler == SIG_DFL, "a handler all the same");
    ruya_lifecycle_sigterm();
    CHECK(frame() == 1 && life.stopping && life.ms_left == 5000, "no stop without the thread");
    setrlimit(RLIMIT_NOFILE, &before);
    FRAMES_UNTIL(REGISTERS == 1);
    FRAMES_UNTIL(life.ms_left < 5000);
}

static void *a_game_thread(void *unused)
{
    ruya_lifecycle own = {0};
    while (!own.stopping) {
        const int r = ruya_lifecycle_update(&own);
        CHECK(r >= 0 && own.paused_ms == (int64_t)own.resumes * 100, "%u pauses, %lld ms", own.resumes, (long long)own.paused_ms);
        usleep(100);
    }
    CHECK(own.ms_left > 0, "stopping without a time");
    ruya_lifecycle_saved();
    return unused;
}

static void threads(void)
{
    pthread_t thread[4];
    playing();
    for (int i = 0; i < 4; i++)
        pthread_create(&thread[i], NULL, a_game_thread, NULL);
    for (int i = 1; i <= 20; i++) {
        door->frozen_ms = i * 100;
        tell(&door->do_resume);
    }
    close_app(5000);
    for (int i = 0; i < 4; i++)
        pthread_join(thread[i], NULL);
    frame();
    CHECK(life.resumes == 20 && DONES == 1, "%u pauses, %d SaveDones", life.resumes, DONES);
}

static void in_a_child(void)
{
    int status = 0;
    playing();
    if (fork() == 0) {
        const ruya_lifecycle before = life;
        failed = 0;
        CHECK(ruya_lifecycle_update(&life) == -ECHILD && memcmp(&before, &life, sizeof life) == 0, "update");
        CHECK(ruya_lifecycle_saved() == -ECHILD && ruya_lifecycle_catch_sigterm() == -ECHILD, "the others");
        _exit(failed != 0);
    }
    wait(&status);
    CHECK(status == 0, "in the child");
}

/* ---- The runner. */

static const struct test tests[] = {
    TEST(without_libsystemd), {"without_the_service", without_the_service, 0}, TEST(no_permission), TEST(not_an_app),
    TEST(no_interface), TEST(not_allowed_then_allowed), TEST(not_allowed_at_a_restart), TEST(never_allowed), TEST(back_from_a_pause), TEST(behind_home),
    TEST(behind_home_at_a_restart), TEST(a_stranger), TEST(saved_in_time), TEST(saved_late), TEST(saved_too_early),
    TEST(stopped_twice), TEST(frozen_while_it_saves), TEST(no_answer_to_saved), TEST(refused_to_save), TEST(saved_past_the_pace),
    TEST(a_restart_before_saved), TEST(a_restart_during_saved), TEST(a_lost_connection), TEST(a_restart_without_the_interface),
    TEST(a_bus_that_hangs_up), TEST(it_sleeps), TEST(sigterm_alone), TEST(sigterm_after_stopping), TEST(stopping_after_sigterm), TEST(a_handler_of_the_game),
    TEST(sigterm_not_asked_for), TEST(no_fd_for_the_thread), TEST(threads), TEST(in_a_child),
};

int main(int argc, char **argv)
{
    (void)argc;
    return run_cases("lifecycle", tests, sizeof tests / sizeof tests[0], NULL, argv + 1);
}
