/* SPDX-License-Identifier: CC0-1.0 */
/* ruya-players: see ruya-players.h. On Linux it asks org.ruyaos.Platform1.Players through ruya-bus; elsewhere there is
 * one "Player 1". */
#include "ruya-players.h"

#include <errno.h>
#include <stdio.h>
#include <string.h>

#ifdef __linux__
#include "ruya-bus.h"
#endif

#define ALONE_COLOR 0x3a5bd9 /* of the "Player 1" that no console named: the blue of the console's own colours */

/* The players when nobody told us who plays. */
static void alone(ruya_players *players, uint32_t revision, int source)
{
    ruya_player *one = &players->player[0];
    memset(players, 0, sizeof *players);
    players->revision = revision;
    players->source = source;
    players->count = 1;
    one->slot = 1;
    one->color = ALONE_COLOR;
    one->person = 1;
    snprintf(one->name, sizeof one->name, "Player 1");
}

#ifdef __linux__
#define ASK_COSTS_MS 1000   /* three asks at once, then one a second: the console's budget is SaveDone's and the ROMs' too */
#define CREDIT_MS (3 * ASK_COSTS_MS)
#define ANSWER_MS 20000     /* the console itself gives up after 10 s on a service behind it that hangs */
#define FIRST_RETRY_MS 1000 /* after an error; then twice as long each time */
#define LAST_RETRY_MS 30000
#define IDLE_MS 3600000

/* Under the bus's lock. */
static ruya_players shown; /* what the games' threads read; only the library's thread changes it */
static int begun;          /* the thread was told to ask */
static int64_t begin_at;   /* it could not start: not again before this time */

/* The thread's own. */
static ruya_players next;
static uint32_t persons[RUYA_PLAYERS_MAX + 1] = {0, 1}; /* by slot. 0: whoever is seen there next is a new one */
static uint32_t last_person = 1;
static ruya_bus_call call;
/* One timer for the pace, a retry, and an answer that does not come. It is set also when there is nothing to do:
 * the bus makes a lost connection anew only while something waits for the console. */
static ruya_bus_timer timer;
static int changed; /* the console said so while the call was on its way, whose answer may be older */
static int64_t retry_ms = FIRST_RETRY_MS;
static int64_t credit = CREDIT_MS, credit_at;

/* Shows `next`, when a game would see a difference. */
static void show(void)
{
    next.revision = shown.revision;
    if (memcmp(&next, &shown, sizeof next) == 0)
        return;
    next.revision++;
    ruya_bus_lock();
    memcpy(&shown, &next, sizeof shown);
    ruya_bus_unlock();
}

/* Another person may have come to any seat but the first, without our seeing that it was empty. */
static void forget_persons(void)
{
    for (int slot = 2; slot <= RUYA_PLAYERS_MAX; slot++)
        persons[slot] = 0;
}

/* ---- Reading an answer. */

/* Of a text that is too long: with `cut` as many whole characters as fit, else nothing. */
static int read_text(sd_bus_message *m, char *to, size_t size, int cut)
{
    const char *text = NULL;
    size_t len;
    int r = ruya_sd.message_read(m, "v", "s", &text);
    if (r < 0)
        return r;
    len = strlen(text);
    if (len >= size) {
        len = cut ? size - 1 : 0;
        while (len > 0 && ((unsigned char)text[len] & 0xc0) == 0x80)
            len--;
    }
    memset(to, 0, size);
    memcpy(to, text, len);
    return 0;
}

/* One a{sv}. A key it does not know is left out, for the console may get more. */
static int read_player(sd_bus_message *m, ruya_player *p)
{
    uint32_t slot = 0;
    int r = ruya_sd.message_enter_container(m, 'a', "{sv}");
    memset(p, 0, sizeof *p);
    while (r >= 0 && (r = ruya_sd.message_enter_container(m, 'e', "sv")) > 0) {
        const char *key = NULL;
        r = ruya_sd.message_read(m, "s", &key);
        if (r < 0)
            break;
        if (strcmp(key, "slot") == 0)
            r = ruya_sd.message_read(m, "v", "u", &slot);
        else if (strcmp(key, "away") == 0)
            r = ruya_sd.message_read(m, "v", "b", &p->away);
        else if (strcmp(key, "color") == 0)
            r = ruya_sd.message_read(m, "v", "u", &p->color);
        else if (strcmp(key, "shared") == 0)
            r = ruya_sd.message_read(m, "v", "b", &p->shared);
        else if (strcmp(key, "name") == 0)
            r = read_text(m, p->name, sizeof p->name, 1);
        else if (strcmp(key, "id") == 0)
            r = read_text(m, p->id, sizeof p->id, 0);
        else if (strcmp(key, "avatar") == 0)
            r = read_text(m, p->avatar, sizeof p->avatar, 0);
        else
            r = ruya_sd.message_skip(m, "v");
        if (r >= 0)
            r = ruya_sd.message_exit_container(m);
    }
    if (r >= 0)
        r = ruya_sd.message_exit_container(m);
    if (r < 0)
        return r;
    if (slot < 1 || slot > RUYA_PLAYERS_MAX)
        return -EIO;
    p->slot = (int)slot;
    p->color &= 0xffffff;
    if (!p->shared) {
        memset(p->id, 0, sizeof p->id);
        memset(p->avatar, 0, sizeof p->avatar);
    }
    if (!p->name[0])
        snprintf(p->name, sizeof p->name, "Player %u", (unsigned)slot);
    return 0;
}

/* The answer's table into `next`, by slot. Negative when it cannot be the table; `next` and `persons` stay then. */
static int read_players(sd_bus_message *m)
{
    ruya_player seats[RUYA_PLAYERS_MAX + 1] = {0}, p;
    int r = ruya_sd.message_enter_container(m, 'a', "a{sv}");
    while (r >= 0 && (r = ruya_sd.message_at_end(m, 0)) == 0) {
        r = read_player(m, &p);
        if (r >= 0 && seats[p.slot].slot)
            r = -EIO;
        if (r >= 0)
            seats[p.slot] = p;
    }
    if (r < 0 || !seats[1].slot)
        return -EIO;
    memset(&next, 0, sizeof next);
    next.source = RUYA_PLAYERS_CONSOLE;
    for (int slot = 1; slot <= RUYA_PLAYERS_MAX; slot++) {
        if (!seats[slot].slot) {
            persons[slot] = 0;
            continue;
        }
        if (!persons[slot])
            persons[slot] = ++last_person;
        seats[slot].person = persons[slot];
        next.player[next.count++] = seats[slot];
    }
    return 0;
}

/* ---- Asking. One call at a time: the answers to two that overlap may come in the other order. */

static void on_players(void *unused, int err, sd_bus_message *m);

static void on_idle(void *unused)
{
    (void)unused;
    ruya_bus_later(&timer, IDLE_MS, on_idle, NULL);
}

static void on_late(void *unused);

/* Asks now, or as soon as the pace allows. No call is on its way. */
static void ask(void *unused)
{
    const int64_t clock = ruya_bus_clock();
    (void)unused;
    credit += clock - credit_at;
    credit_at = clock;
    if (credit > CREDIT_MS)
        credit = CREDIT_MS;
    if (credit < ASK_COSTS_MS) {
        ruya_bus_later(&timer, ASK_COSTS_MS - credit, ask, NULL);
        return;
    }
    credit -= ASK_COSTS_MS;
    changed = 0;
    call = (ruya_bus_call){
        .interface = "org.ruyaos.Platform1.Players", .member = "GetPlayers", .answered = on_players};
    ruya_bus_ask(&call);
    ruya_bus_later(&timer, ANSWER_MS, on_late, NULL);
}

static void ask_after_an_error(void)
{
    ruya_bus_later(&timer, retry_ms, ask, NULL);
    retry_ms = retry_ms * 2 < LAST_RETRY_MS ? retry_ms * 2 : LAST_RETRY_MS;
}

static void on_late(void *unused)
{
    (void)unused;
    if (!ruya_bus_sent(&call)) { /* it waits for its turn or for the service: the bus sends it, or ends it */
        ruya_bus_later(&timer, ANSWER_MS, on_late, NULL);
        return;
    }
    ruya_bus_say("GetPlayers: no answer");
    ruya_bus_drop(&call);
    forget_persons(); /* the answer that we shall not see may have left a seat out */
    ask_after_an_error();
}

static void on_players(void *unused, int err, sd_bus_message *m)
{
    (void)unused;
    if (err == 0 && read_players(m) < 0) {
        ruya_bus_say("GetPlayers: the answer is no table of players");
        forget_persons(); /* it too may have left a seat out */
        err = -EIO;
    }
    if (err == 0) {
        show();
        retry_ms = FIRST_RETRY_MS;
        if (changed)
            ask(NULL);
        else
            on_idle(NULL);
    } else if ((err == -ENOSYS || err == -EPERM) && shown.source != RUYA_PLAYERS_CONSOLE) {
        ruya_bus_never(&timer); /* no console for this program: do not ask again */
        alone(&next, 0, RUYA_PLAYERS_NO_CONSOLE);
        show();
    } else {
        ask_after_an_error();
    }
}

/* ---- What the bus tells us. */

static void on_signal(const char *member, sd_bus_message *m)
{
    (void)m;
    if (strcmp(member, "PlayersChanged") != 0)
        return;
    if (ruya_bus_sent(&call))
        changed = 1;
    else if (!ruya_bus_busy(&call))
        ask(NULL);
}

/* The next service knows nothing of what this one told us. */
static void on_left(void)
{
    ruya_bus_drop(&call);
    forget_persons();
    retry_ms = FIRST_RETRY_MS;
    ask(NULL);
}

/* To the service a new connection is a stranger. A call that was on its way is on its way again. */
static void on_lost(void)
{
    forget_persons();
    if (!ruya_bus_busy(&call))
        ask(NULL);
}

static ruya_bus_part part = {
    .interface = "org.ruyaos.Platform1.Players", .signal = on_signal, .left = on_left, .lost = on_lost};

static void begin(void *unused)
{
    ruya_bus_join(&part); /* the match first: no change between it and the answer is missed */
    ask(unused);
}

/* ---- The game's threads. */

int ruya_players_update(ruya_players *players)
{
    static ruya_bus_step step;
    int start, news;
    if (!players)
        return -EINVAL;
    if (ruya_bus_forked()) { /* the lock may be held for ever */
        if (!players->count)
            alone(players, 0, RUYA_PLAYERS_NOT_YET);
        return -ECHILD;
    }
    ruya_bus_lock();
    if (!shown.revision)
        alone(&shown, 1, RUYA_PLAYERS_NOT_YET);
    news = players->revision != shown.revision;
    if (news)
        *players = shown;
    start = !begun && ruya_bus_clock() >= begin_at;
    begun |= start;
    ruya_bus_unlock();
    if (start && ruya_bus_post(&step, begin, NULL) < 0) { /* no memory or no fd, which may pass */
        ruya_bus_lock();
        begun = 0;
        begin_at = ruya_bus_clock() + FIRST_RETRY_MS;
        ruya_bus_unlock();
    }
    return news;
}
#else
int ruya_players_update(ruya_players *players)
{
    if (!players)
        return -EINVAL;
    if (players->revision)
        return 0;
    alone(players, 1, RUYA_PLAYERS_NO_CONSOLE);
    return 1;
}
#endif
