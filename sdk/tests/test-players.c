/* SPDX-License-Identifier: CC0-1.0 */
/*
 * ruya-players against a door that says what the test tells it to (fake-door.h). Each case runs in a process of its
 * own, on a bus of its own (door-cases.h). What ruya-bus does for every part, test-roms.c shows.
 *
 *     test-players [<case>...]     all of them, or those named
 */
#define _GNU_SOURCE
#include "door-cases.h"
#include "ruya-players.h"

/* ---- Helpers. */

#define RED 0xc8372b
#define GREY 0x6b7280

static ruya_players players; /* the game's */
#define CALLS door->on[GET_PLAYERS].calls

static void seat(int i, uint32_t slot, uint32_t color, int away)
{
    struct fake_player *p = &door->players[i];
    memset(p, 0, sizeof *p);
    p->slot = slot;
    p->color = color;
    p->away = away;
    snprintf(p->name, sizeof p->name, "Player %u", slot);
    if (door->player_count <= i)
        door->player_count = i + 1;
}

static void tell(void)
{
    door->do_players = 1;
    UNTIL(!door->do_players);
}

/* What a game does, once per frame. */
static int frame(void)
{
    const int r = ruya_players_update(&players);
    CHECK(r == 0 || r == 1, "update says %d", r);
    CHECK(players.count >= 1 && players.count <= 4 && players.player[0].slot == 1 && players.player[0].person == 1,
          "%d players, the first in slot %d, person %u", players.count, players.player[0].slot, players.player[0].person);
    for (size_t i = 0; i < sizeof players.reserved; i++)
        CHECK(!players.reserved[i], "reserved");
    for (int i = 0; i < players.count; i++)
        for (size_t j = 0; j < sizeof players.player[i].reserved; j++)
            CHECK(!players.player[i].reserved[j], "reserved, player %d", i);
    return r;
}

#define FRAMES_UNTIL(condition) UNTIL((frame(), (condition)))

/* Who sits there; an empty record when nobody does. */
static const ruya_player *in(int slot)
{
    static const ruya_player nobody;
    for (int i = 0; i < players.count; i++)
        if (players.player[i].slot == slot)
            return &players.player[i];
    return &nobody;
}

static uint32_t person(int slot)
{
    CHECK(in(slot)->slot, "nobody in slot %d", slot);
    return in(slot)->person;
}

static void two_seats(void)
{
    seat(0, 1, RED, 0);
    seat(1, 2, GREY, 0);
}

/* The game runs, and has seen players 1 and 2. */
static void two_play(void)
{
    two_seats();
    FRAMES_UNTIL(players.source == RUYA_PLAYERS_CONSOLE);
    CHECK(players.count == 2 && in(2)->slot && in(2)->person > 1, "%d players", players.count);
}

/* Nothing changes for so long. */
static void stays(int ms, const char *what)
{
    const ruya_players before = players;
    const int64_t begin = ms_now();
    while (ms_now() - begin < ms) {
        frame();
        usleep(5000);
    }
    CHECK(memcmp(&before, &players, sizeof before) == 0, "%s: the table changed", what);
}

static void alone_from(int source, const char *what)
{
    CHECK(players.source == source && players.count == 1 && players.player[0].slot == 1 && !players.player[0].away &&
              players.player[0].color && strcmp(players.player[0].name, "Player 1") == 0,
          "%s: source %d, %d players", what, players.source, players.count);
}

/* ---- What the console says. */

static void the_first_answer(void)
{
    ruya_players late = {0};
    uint32_t revision;
    two_seats();
    door->on[GET_PLAYERS].hang = 1;
    CHECK(frame() == 1 && players.revision, "the first frame");
    alone_from(RUYA_PLAYERS_NOT_YET, "before the answer");
    UNTIL(CALLS == 1);
    CHECK(frame() == 0, "nothing changed");
    revision = players.revision;
    door->on[GET_PLAYERS].hang = 0;
    FRAMES_UNTIL(players.source == RUYA_PLAYERS_CONSOLE);
    CHECK(players.revision != revision, "the same revision");
    CHECK(players.count == 2 && players.player[0].color == RED && players.player[1].color == GREY && in(2)->slot && person(2) > 1,
          "%d players", players.count);
    CHECK(ruya_players_update(&late) == 1 && memcmp(&late, &players, sizeof late) == 0, "a second struct");
    CHECK(ruya_players_update(&late) == 0 && frame() == 0, "nothing changed");
    stays(1500, "nothing happened");
    CHECK(CALLS == 1, "asked %d times", CALLS);
}

static void leave_and_join(void)
{
    uint32_t third;
    two_play();
    const uint32_t second = person(2);
    seat(2, 4, RED, 1); /* gaps, any order, away */
    seat(1, 3, RED, 0);
    tell();
    FRAMES_UNTIL(players.count == 3);
    CHECK(players.player[1].slot == 3 && players.player[2].slot == 4 && players.player[2].away && !players.player[1].away,
          "slots %d and %d", players.player[1].slot, players.player[2].slot);
    third = person(3);
    CHECK(third > second && person(4) > second && person(4) != third, "%u, then %u and %u", second, third, person(4));
    seat(0, 4, RED, 0); /* the controller is back */
    seat(1, 2, GREY, 0);
    seat(2, 1, RED, 1);
    tell();
    FRAMES_UNTIL(in(2)->slot);
    CHECK(players.count == 3 && !in(4)->away && in(1)->away, "%d players", players.count);
    CHECK(person(2) > person(4) && person(2) != second && person(4) > second, "slot 2 was empty: person %u", person(2));
}

/* Another person takes seat 2, and the game had no frame meanwhile: everything is as it was but `person`. */
static void a_swap_between_two_frames(void)
{
    two_play();
    const uint32_t second = person(2), revision = players.revision;
    door->swapped = 2;
    tell();
    UNTIL(CALLS == 3);
    usleep(200000);
    CHECK(frame() == 1 && players.revision != revision, "a swap is no change");
    CHECK(players.count == 2 && in(2)->slot && in(2)->color == GREY && !in(2)->away, "%d players", players.count);
    CHECK(person(2) != second, "still person %u", second);
}

static void other_things_keep_the_person(void)
{
    two_play();
    const uint32_t second = person(2);
    seat(1, 2, RED, 1);
    tell();
    FRAMES_UNTIL(in(2)->slot && in(2)->away);
    CHECK(in(2)->color == RED && person(2) == second, "person %u, then %u", second, person(2));
    says(GET_PLAYERS, "failed", 1);
    seat(1, 2, RED, 0);
    tell();
    FRAMES_UNTIL(!in(2)->away);
    CHECK(person(2) == second, "after an error: person %u, then %u", second, person(2));
}

/* Part 2 of the contract: the record has the fields already. */
static void a_shared_name(void)
{
    struct fake_player *p = &door->players[1];
    two_seats();
    p->shared = 1;
    snprintf(p->name, sizeof p->name, "Ada");
    snprintf(p->id, sizeof p->id, "0123456789abcdef0123456789abcdef");
    snprintf(p->avatar, sizeof p->avatar, "picture");
    FRAMES_UNTIL(in(2)->slot);
    CHECK(in(2)->shared && strcmp(in(2)->name, "Ada") == 0 && strcmp(in(2)->id, p->id) == 0 && strcmp(in(2)->avatar, "picture") == 0,
          "%s, %s, %s", in(2)->name, in(2)->id, in(2)->avatar);
    const uint32_t second = person(2);
    p->shared = 0; /* a no: nothing of them is left, whatever the record holds */
    p->name[0] = '\0';
    tell();
    FRAMES_UNTIL(!in(2)->shared);
    CHECK(strcmp(in(2)->name, "Player 2") == 0 && !in(2)->id[0] && !in(2)->avatar[0], "%s, %s, %s", in(2)->name, in(2)->id, in(2)->avatar);
    CHECK(person(2) == second, "a yes and a no are the same person");
}

static void long_texts(void)
{
    struct fake_player *p = &door->players[1];
    two_seats();
    p->shared = 1;
    p->color = 0xff000000 | RED;
    strcpy(p->name, "x"); /* 1 + 40 * 3 bytes: 67 fit, and the 23rd character ends at 70 */
    for (int i = 0; i < 40; i++)
        strcat(p->name, "\xe2\x82\xac");
    memset(p->id, 'a', 36);
    memset(p->avatar, 'b', 68);
    FRAMES_UNTIL(in(2)->slot);
    CHECK(strlen(in(2)->name) == 67 && memcmp(in(2)->name, p->name, 67) == 0, "%d bytes of the name", (int)strlen(in(2)->name));
    CHECK(!in(2)->id[0] && !in(2)->avatar[0], "half an id is another id: %s, %s", in(2)->id, in(2)->avatar);
    CHECK(in(2)->color == RED, "%08x", in(2)->color);
    memmove(p->name, p->name + 1, 121); /* 22 characters are 66 bytes */
    p->id[35] = p->avatar[67] = '\0';
    tell();
    FRAMES_UNTIL(in(2)->id[0]);
    CHECK(strlen(in(2)->name) == 66 && memcmp(in(2)->name, p->name, 66) == 0, "%d bytes of the name", (int)strlen(in(2)->name));
    CHECK(strlen(in(2)->id) == 35 && strlen(in(2)->avatar) == 67, "%s, %s", in(2)->id, in(2)->avatar);
}

/* An answer that cannot be changes nothing, and the next good one may show another person. */
static void broken_answers(void)
{
    two_play();
    for (int i = 0; i < 5; i++) {
        static const char *const what[] = {"slot 0", "slot 5", "slot 2 twice", "nobody in slot 1", "a slot that is a text"};
        const int calls = CALLS;
        const uint32_t second = person(2);
        if (i < 2)
            seat(1, i ? 5 : 0, RED, 0);
        else if (i == 2)
            seat(2, 2, RED, 0);
        else if (i == 3)
            seat(0, 3, RED, 0);
        door->text_slot = i == 4;
        tell();
        UNTIL(CALLS == calls + 1);
        stays(500, what[i]);
        door->text_slot = 0;
        door->player_count = 2;
        two_seats();
        FRAMES_UNTIL(person(2) != second); /* it asks again by itself */
        CHECK(CALLS == calls + 2, "%s: asked %d times", what[i], CALLS - calls);
    }
}

/* ---- When the console is asked. */

/* A change while the call is on its way: that answer may be the old table, so the console is asked once more. */
static void a_change_while_it_answers(void)
{
    two_play();
    door->on[GET_PLAYERS].hang = 1;
    tell();
    UNTIL(CALLS == 2);
    tell();
    tell();
    usleep(200000);
    CHECK(CALLS == 2, "two calls at a time");
    door->on[GET_PLAYERS].hang = 0;
    UNTIL(CALLS == 3);
    usleep(1500000);
    CHECK(CALLS == 3, "asked %d times", CALLS);
    CHECK(frame() == 0, "the same answer is a change");
}

/* Something changes after every answer: three calls at once, then one a second. */
static void a_storm(void)
{
    const int64_t *at = door->on[GET_PLAYERS].at;
    two_seats();
    door->changes = 6;
    FRAMES_UNTIL(CALLS == 7);
    CHECK(at[2] - at[0] < 800, "the first three took %d ms", (int)(at[2] - at[0]));
    for (int i = 3; i < 7; i++)
        CHECK(at[i] - at[i - 1] > 700 && at[i] - at[0] < (i - 2) * 1000 + 800, "call %d came after %d ms", i + 1, (int)(at[i] - at[0]));
}

/* Nothing to do: the thread sleeps without a limit. Whatever happens then wakes it, and a freeze in that sleep costs
 * nothing that comes after it. */
static void it_sleeps(void)
{
    two_play();
    UNTIL(bus_wait == -1);
    const int waits = bus_waits;
    usleep(2500000);
    CHECK(bus_waits == waits && CALLS == 1, "it woke up %d times", bus_waits - waits);
    for (int i = 0; i < 5; i++) { /* other programs come and go */
        sd_bus *other = NULL;
        CHECK(sd_bus_open_system(&other) >= 0 && sd_bus_request_name(other, "org.example.Other", 0) >= 0, "another program");
        sd_bus_flush_close_unref(other);
    }
    usleep(300000);
    CHECK(bus_waits == waits, "other programs woke it up %d times", bus_waits - waits);

    freeze_at = 1; /* as it wakes up for the signal */
    seat(1, 2, RED, 0);
    tell();
    FRAMES_UNTIL(in(2)->color == RED);
    CHECK(froze_at && CALLS == 2, "not frozen, or asked %d times", CALLS);

    UNTIL(bus_wait == -1);
    uint32_t second = person(2);
    shutdown(bus_fd, SHUT_RDWR);
    FRAMES_UNTIL(person(2) != second);

    UNTIL(bus_wait == -1);
    second = person(2);
    freeze_at = 1; /* as it hears that the service left; and it stays away for a while */
    door->do_leave = 1;
    UNTIL(!door->do_leave && freeze_at <= 0);
    usleep(1500000);
    CHECK(frame() == 0, "the table changed without an answer");
    door->do_come = 1;
    const int64_t begin = ms_now();
    FRAMES_UNTIL(person(2) != second);
    CHECK(ms_now() - begin < 500, "it saw the service %d ms after it came back", (int)(ms_now() - begin));
}

/* Ten minutes in which nothing happens: nobody polls, and a change is still heard. */
static void it_never_polls(void)
{
    two_play();
    ahead_ms += 600000;
    usleep(1500000);
    CHECK(CALLS == 1, "asked %d times", CALLS);
    door->player_count = 1;
    tell();
    FRAMES_UNTIL(players.count == 1);
}

/* ---- Errors. */

/* Another service may say something else, so it is asked at the first pace again. */
static void not_allowed_at_a_restart(void)
{
    const int64_t *at = door->on[GET_PLAYERS].at;
    says(GET_PLAYERS, "not-allowed", -1);
    frame();
    UNTIL(CALLS == 3); /* the next one is 4 s away */
    restart(0);
    UNTIL(CALLS == 5);
    CHECK(at[4] - at[3] > 900 && at[4] - at[3] < 1900, "asked again after %d ms", (int)(at[4] - at[3]));
}

static void not_allowed_then_allowed(void)
{
    const int64_t *at = door->on[GET_PLAYERS].at;
    two_seats();
    says(GET_PLAYERS, "not-allowed", 2);
    frame();
    UNTIL(CALLS == 2);
    CHECK(frame() == 0, "an error is a change");
    alone_from(RUYA_PLAYERS_NOT_YET, "not allowed yet");
    FRAMES_UNTIL(players.source == RUYA_PLAYERS_CONSOLE);
    CHECK(at[1] - at[0] > 900 && at[2] - at[1] > 1900, "asked again after %d and %d ms", (int)(at[1] - at[0]), (int)(at[2] - at[1]));
    const uint32_t second = person(2);
    says(GET_PLAYERS, "not-allowed", 1);
    door->player_count = 1;
    tell();
    UNTIL(CALLS == 4);
    CHECK(frame() == 0 && in(2)->slot && person(2) == second, "an error took the table away");
    FRAMES_UNTIL(players.count == 1);
    CHECK(at[4] - at[3] < 1800, "after an ok it waited %d ms", (int)(at[4] - at[3]));
}

/* The longest pause between two asks is 30 s: 1, 2, 4, 8, 16, 30, 30... */
static void failed_for_ever(void)
{
    two_play();
    says(GET_PLAYERS, "failed", -1);
    fast = 1;
    tell();
    UNTIL(ahead_ms > 200000);
    fast = 0;
    CHECK(CALLS >= 9 && CALLS <= 12, "asked %d times", CALLS);
    CHECK(frame() == 0 && in(2)->slot, "the table is gone");
    door->player_count = 1;
    says(GET_PLAYERS, "ok", 0);
    fast = 1;
    FRAMES_UNTIL(players.count == 1);
    fast = 0;
}

/* The bus itself asks again for 15 s; then this does, and not at once. */
static void rate_limited_for_long(void)
{
    two_play();
    const uint32_t second = person(2);
    door->player_count = 2;
    seat(1, 2, RED, 0);
    says(GET_PLAYERS, "rate-limited", 14);
    fast = 1;
    tell();
    FRAMES_UNTIL(in(2)->color == RED);
    fast = 0;
    CHECK(CALLS == 16 && person(2) == second, "asked %d times, person %u, then %u", CALLS, second, person(2));
}

/* No answer at all. The one that never came may have shown seat 2 empty. */
static void no_answer(void)
{
    two_play();
    const uint32_t second = person(2);
    door->on[GET_PLAYERS].hang = 1;
    fast = 1;
    tell();
    UNTIL(CALLS == 3);
    fast = 0;
    CHECK(ahead_ms > 19000 && ahead_ms < 24000, "asked again after %lld ms", (long long)ahead_ms);
    CHECK(frame() == 0, "the table changed without an answer");
    door->on[GET_PLAYERS].hang = 0;
    FRAMES_UNTIL(person(2) != second);
}

/* The console stops the game while it asks: its answer is "not-allowed", and no signal follows. */
static void frozen_as_it_asks(void)
{
    two_play();
    door->on[GET_PLAYERS].hang = 1;
    says(GET_PLAYERS, "not-allowed", 1);
    door->player_count = 1;
    tell();
    UNTIL(CALLS == 2);
    door->stop_ms = 4000;
    door->on[GET_PLAYERS].hang = 0;
    FRAMES_UNTIL(players.count == 1);
    CHECK(CALLS == 3, "asked %d times", CALLS);
}

/* ---- The service goes and comes, and so does the connection. */

/* The same seats after a restart: nobody knows whether the same people sit in them. */
static void a_restart(void)
{
    two_play();
    const uint32_t second = person(2);
    door->do_leave = 1;
    UNTIL(!door->do_leave);
    stays(500, "the service is away");
    door->do_come = 1;
    FRAMES_UNTIL(person(2) != second);
    CHECK(CALLS == 2 && players.count == 2, "asked %d times", CALLS);
    door->player_count = 1; /* and the new one's signals are heard */
    tell();
    FRAMES_UNTIL(players.count == 1);
}

static void a_restart_while_it_answers(void)
{
    two_play();
    const uint32_t second = person(2);
    door->on[GET_PLAYERS].hang = 1;
    tell();
    UNTIL(CALLS == 2);
    restart(0);
    FRAMES_UNTIL(person(2) != second);
    CHECK(CALLS == 3, "asked %d times", CALLS);
}

/* Away for longer than any call waits for it. */
static void away_for_long(void)
{
    two_play();
    const uint32_t second = person(2);
    fast = 1;
    door->do_leave = 1;
    UNTIL(ahead_ms > 120000);
    fast = 0;
    CHECK(frame() == 0 && players.source == RUYA_PLAYERS_CONSOLE, "the table is gone");
    door->do_come = 1;
    const int64_t begin = ms_now();
    FRAMES_UNTIL(person(2) != second);
    CHECK(CALLS == 2 && ms_now() - begin < 500, "asked %d times, after %d ms", CALLS, (int)(ms_now() - begin));
}

/* The connection ends while nothing is asked. */
static void a_lost_connection(void)
{
    two_play();
    const uint32_t second = person(2);
    shutdown(bus_fd, SHUT_RDWR);
    FRAMES_UNTIL(person(2) != second);
    CHECK(CALLS == 2 && players.count == 2, "asked %d times", CALLS);
    door->player_count = 1;
    tell();
    FRAMES_UNTIL(players.count == 1);
}

static void lost_while_it_answers(void)
{
    two_play();
    const uint32_t second = person(2);
    door->on[GET_PLAYERS].hang = 1;
    tell();
    UNTIL(CALLS == 2);
    shutdown(bus_fd, SHUT_RDWR);
    UNTIL(CALLS == 3);
    door->on[GET_PLAYERS].hang = 0;
    FRAMES_UNTIL(person(2) != second);
    usleep(1500000);
    CHECK(CALLS == 3, "asked %d times", CALLS);
}

/* ---- No console. */

static void it_is_over(const char *what, int calls)
{
    FRAMES_UNTIL(players.source == RUYA_PLAYERS_NO_CONSOLE);
    alone_from(RUYA_PLAYERS_NO_CONSOLE, what);
    fast = 1;
    usleep(1000000); /* more than a minute, if the library waited for anything */
    fast = 0;
    CHECK(CALLS == calls, "%s: asked %d times", what, CALLS);
}

static void not_an_app(void)
{
    two_seats();
    says(GET_PLAYERS, "not-an-app", 1);
    it_is_over("not an app", 1);
    restart(0); /* another service may say something else */
    FRAMES_UNTIL(players.source == RUYA_PLAYERS_CONSOLE);
}

static void no_permission(void)
{
    says(GET_PLAYERS, "!AccessDenied", 1);
    it_is_over("no permission", 1);
}

/* A console from before this interface. */
static void no_interface(void)
{
    says(GET_PLAYERS, "!UnknownInterface", 1);
    two_seats();
    it_is_over("no interface", 1);
    says(GET_PLAYERS, "!UnknownObject", 1);
    restart(0);
    UNTIL(CALLS == 2);
    it_is_over("a service that has no object yet", 2);
    restart(0); /* the next one has it */
    FRAMES_UNTIL(players.source == RUYA_PLAYERS_CONSOLE);
}

static void without_libsystemd(void)
{
    no_library = 1;
    it_is_over("no libsystemd", 0);
}

static void without_the_service(void)
{
    two_seats();
    it_is_over("no service", 0);
    door->do_come = 1;
    FRAMES_UNTIL(players.source == RUYA_PLAYERS_CONSOLE);
    CHECK(CALLS == 1, "asked %d times", CALLS);
}

static void a_bus_that_hangs_up(void)
{
    slam_here();
    it_is_over("a bus that hangs up", 0);
    const int before = slammed;
    usleep(2000000);
    CHECK(slammed == before, "it connects again and again");
}

/* ---- The game's threads. */

static void no_fd_for_the_thread(void)
{
    two_seats();
    const struct rlimit before = room_for(3);
    CHECK(frame() == 1, "the first frame");
    alone_from(RUYA_PLAYERS_NOT_YET, "no thread");
    stays(300, "no thread");
    setrlimit(RLIMIT_NOFILE, &before);
    FRAMES_UNTIL(players.source == RUYA_PLAYERS_CONSOLE);
}

static void *a_game_thread(void *stop)
{
    ruya_players *own = calloc(1, sizeof *own);
    uint32_t revision = 0;
    while (!*(atomic_int *)stop) {
        const int r = ruya_players_update(own);
        CHECK(r == (own->revision != revision) && own->count >= 1 && own->player[0].slot == 1, "update says %d", r);
        for (int i = 0; i < own->count; i++)
            CHECK(own->player[i].name[7] == '0' + own->player[i].slot, "half a table: %s in slot %d", own->player[i].name, own->player[i].slot);
        revision = own->revision;
        usleep(100);
    }
    return own;
}

static void threads(void)
{
    static atomic_int stop;
    pthread_t thread[4];
    two_seats();
    door->changes = 4;
    for (int i = 0; i < 4; i++)
        pthread_create(&thread[i], NULL, a_game_thread, &stop);
    for (int i = 0; CALLS < 5 && i < 4000; i++) {
        door->player_count = 1 + (i >> 5 & 1);
        frame();
        usleep(2000);
    }
    CHECK(CALLS == 5, "asked %d times", CALLS);
    usleep(300000);
    stop = 1;
    frame();
    for (int i = 0; i < 4; i++) {
        void *own;
        pthread_join(thread[i], &own);
        CHECK(memcmp(own, &players, sizeof players) == 0, "two threads see two tables");
        free(own);
    }
}

static void update_is_quick(void)
{
    int slow = 0;
    two_seats();
    door->on[GET_PLAYERS].hang = 1;
    for (int i = 0; i < 2000; i++) {
        struct timespec a, b;
        clock_gettime(CLOCK_MONOTONIC, &a);
        ruya_players_update(&players);
        clock_gettime(CLOCK_MONOTONIC, &b);
        slow += (b.tv_sec - a.tv_sec) * 1000000000 + b.tv_nsec - a.tv_nsec > 1000000;
        usleep(1000);
    }
    CHECK(slow <= 20, "%d of 2000 frames waited longer than 1 ms", slow); /* the PC is busy: some are its fault */
}

static void in_a_child(void)
{
    int status = 0;
    two_play();
    if (fork() == 0) {
        ruya_players own = {0}, before = players;
        failed = 0;
        CHECK(ruya_players_update(&own) == -ECHILD && own.count == 1 && own.player[0].slot == 1, "a new one: %d players", own.count);
        CHECK(ruya_players_update(&players) == -ECHILD && memcmp(&before, &players, sizeof before) == 0, "the parent's");
        _exit(failed != 0);
    }
    wait(&status);
    CHECK(status == 0, "in the child");
}

/* ---- The runner. */

static const struct test tests[] = {
    TEST(without_libsystemd), {"without_the_service", without_the_service, 0}, TEST(a_bus_that_hangs_up), TEST(not_an_app),
    TEST(no_permission), TEST(no_interface), TEST(a_storm), TEST(broken_answers), TEST(not_allowed_then_allowed), TEST(not_allowed_at_a_restart), TEST(frozen_as_it_asks),
    TEST(the_first_answer), TEST(leave_and_join), TEST(a_swap_between_two_frames), TEST(other_things_keep_the_person),
    TEST(it_sleeps), TEST(a_shared_name), TEST(long_texts), TEST(a_change_while_it_answers), TEST(it_never_polls), TEST(failed_for_ever),
    TEST(rate_limited_for_long), TEST(no_answer), TEST(a_restart), TEST(a_restart_while_it_answers), TEST(away_for_long),
    TEST(a_lost_connection), TEST(lost_while_it_answers), TEST(no_fd_for_the_thread), TEST(threads), TEST(update_is_quick),
    TEST(in_a_child),
};

int main(int argc, char **argv)
{
    (void)argc;
    return run_cases("players", tests, sizeof tests / sizeof tests[0], NULL, argv + 1);
}
