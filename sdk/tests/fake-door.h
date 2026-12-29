/* SPDX-License-Identifier: CC0-1.0 */
/*
 * A door of org.ruyaos.Platform1 (Roms, Players, Lifecycle) that says what a test tells it to, also what the console never
 * says: a word nobody knows, a member named "../x", no answer at all. It is a process of its own on a bus of its own;
 * the test and it share one block of memory. What the real door does is tested with the developer mock, by the
 * samples.
 */
#ifndef FAKE_DOOR_H
#define FAKE_DOOR_H

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

/* The few functions of libsystemd the door uses, so that the test needs no headers of it. */
typedef struct sd_bus sd_bus;
typedef struct sd_bus_message sd_bus_message;
typedef struct sd_bus_slot sd_bus_slot;
int sd_bus_open_system(sd_bus **bus);
int sd_bus_process(sd_bus *bus, sd_bus_message **m);
int sd_bus_wait(sd_bus *bus, uint64_t usec);
int sd_bus_flush(sd_bus *bus);
sd_bus *sd_bus_flush_close_unref(sd_bus *bus);
int sd_bus_request_name(sd_bus *bus, const char *name, uint64_t flags);
int sd_bus_release_name(sd_bus *bus, const char *name);
int sd_bus_add_object(sd_bus *bus, sd_bus_slot **slot, const char *path,
                      int (*fn)(sd_bus_message *m, void *arg, void *error), void *arg);
int sd_bus_send(sd_bus *bus, sd_bus_message *m, uint64_t *cookie);
int sd_bus_message_new_method_return(sd_bus_message *call, sd_bus_message **m);
int sd_bus_message_new_signal(sd_bus *bus, sd_bus_message **m, const char *path, const char *interface, const char *member);
int sd_bus_message_set_destination(sd_bus_message *m, const char *destination);
int sd_bus_message_append(sd_bus_message *m, const char *types, ...);
int sd_bus_message_open_container(sd_bus_message *m, char type, const char *contents);
int sd_bus_message_close_container(sd_bus_message *m);
int sd_bus_message_read(sd_bus_message *m, const char *types, ...);
int sd_bus_message_enter_container(sd_bus_message *m, char type, const char *contents);
int sd_bus_message_exit_container(sd_bus_message *m);
int sd_bus_message_rewind(sd_bus_message *m, int complete);
int sd_bus_message_skip(sd_bus_message *m, const char *types);
const char *sd_bus_message_get_sender(sd_bus_message *m);
const char *sd_bus_message_get_member(sd_bus_message *m);
int sd_bus_reply_method_errorf(sd_bus_message *call, const char *name, const char *format, ...);
sd_bus_message *sd_bus_message_ref(sd_bus_message *m);
sd_bus_message *sd_bus_message_unref(sd_bus_message *m);

enum method { LIST_ROMS, REQUEST, CANCEL, OPEN_ROM, GET_PLAYERS, REGISTER, SAVE_DONE, METHODS };
static const char *const method_names[METHODS] = {"ListRoms", "RequestRomAccess", "CancelRomAccess", "OpenRom", "GetPlayers",
                                                   "Register", "SaveDone"};

#define REQUEST_ID "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" /* and one digit, the number of the question */

struct fake_rom {
    char id[40], system[40], sha1[48], title[40];
    uint32_t members, header;
    int away; /* its drive is not connected */
};

struct fake_player {
    uint32_t slot, color;
    int away, shared;
    char name[300], id[80], avatar[300];
};

struct door {
    struct {
        char word[48];     /* the status; "!Name": the D-Bus error org.freedesktop.DBus.Error.Name */
        atomic_int times;  /* how often `word` is said before "ok"; -1: always */
        atomic_int hang;   /* no answer until this is 0 again; the answer comes then */
        atomic_int slow_ms; /* the answers come so long after the last call, so calls that go together meet here */
        atomic_int calls;
        int64_t at[256];
        int beside[256];   /* per call: how many before it had no answer yet when it came */
    } on[METHODS];
    struct fake_rom roms[8];
    atomic_int held;        /* so many of `roms` are held */
    atomic_int allowed;     /* ListRoms of a system and of all is allowed */
    atomic_int many;        /* and lists so many ROMs, made up */
    atomic_int floods;      /* a page has every ROM, whatever was asked for */
    atomic_int grows;       /* the second page starts one earlier: a ROM was added */
    char name[300];         /* the name of every member but the first, when set */
    char first[300];        /* the first member's name, when set */
    atomic_int pipe;        /* the fds are of a pipe */
    char scope[64];         /* the last request's scope */
    char asked_sha1s[17][48];
    atomic_int sha1_count;
    char answer[48];        /* the status of the answer, and its ids */
    char answer_ids[4][40];
    atomic_int stranger;    /* the next answer comes from somebody else on the bus */
    atomic_int stop_ms;     /* the answer that hangs: stop the test for so long, and answer meanwhile */
    atomic_int withdrawn;   /* questions that a CancelRomAccess ended */
    struct fake_player players[6];
    atomic_int player_count;
    atomic_int text_slot;   /* `slot` is a text */
    atomic_int swapped;     /* another person took this seat: the next answer leaves it out, and PlayersChanged follows */
    atomic_int changes;     /* after so many answers more, something changed again: PlayersChanged */
    atomic_int stopping_ms; /* the time in the next Stopping */
    atomic_llong frozen_ms; /* and in the next Resume */
    atomic_int do_stopping, do_resume, do_background;
    atomic_int do_answer, do_held, do_players, do_leave, do_come;
    atomic_int do_restart;  /* right after the next answer of OpenRom, before anything else: a new process has the name */
};

static int64_t ms_now(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static struct {
    struct door *door;
    sd_bus *bus;
    char client[64];
    sd_bus_message *waiting[METHODS][4]; /* the calls that hang, in their order */
    int questions;
    char open[40]; /* the question that is open, as the console keeps it: until its answer, its withdrawal or a restart */
} fake;

static void fake_check(int r, const char *what)
{
    if (r < 0) {
        fprintf(stderr, "fake door: %s: %s\n", what, strerror(-r));
        exit(1);
    }
}
#define CHECKED(call) fake_check(call, #call)

static void append_record(sd_bus_message *m, const struct fake_rom *rom)
{
    CHECKED(sd_bus_message_open_container(m, 'a', "{sv}"));
    CHECKED(sd_bus_message_append(m, "{sv}{sv}{sv}{sv}{sv}{sv}{sv}", "id", "s", rom->id, "system", "s", rom->system, "title", "s",
                                  rom->title, "hashes", "a{ss}", 2, "crc32", "00000000", "sha1", rom->sha1, "header", "u",
                                  rom->header, "available", "b", !rom->away, "a-new-key", "(ss)", "x", "y"));
    CHECKED(sd_bus_message_open_container(m, 'e', "sv"));
    CHECKED(sd_bus_message_append(m, "s", "members"));
    CHECKED(sd_bus_message_open_container(m, 'v', "a(sta{ss})"));
    CHECKED(sd_bus_message_open_container(m, 'a', "(sta{ss})"));
    for (uint32_t i = 0; i < rom->members; i++)
        CHECKED(sd_bus_message_append(m, "(sta{ss})", "x", (uint64_t)1, 1, "sha1", rom->sha1));
    for (int i = 0; i < 4; i++)
        CHECKED(sd_bus_message_close_container(m));
}

static void append_list(sd_bus_message *m, const char *scope, uint32_t offset, uint32_t limit)
{
    struct door *door = fake.door;
    CHECKED(sd_bus_message_open_container(m, 'a', "a{sv}"));
    if (strcmp(scope, "held") == 0) {
        for (int i = 0; i < door->held; i++)
            append_record(m, &door->roms[i]);
    } else {
        uint32_t from = offset - (offset && door->grows ? 1 : 0);
        for (uint32_t i = from; i < (uint32_t)door->many && (door->floods || i < from + limit); i++) {
            struct fake_rom rom = {.system = "snes", .sha1 = "1111111111111111111111111111111111111111", .members = 1};
            snprintf(rom.id, sizeof rom.id, "%032x", i + 1);
            snprintf(rom.title, sizeof rom.title, "Game %u", i);
            append_record(m, &rom);
        }
    }
    CHECKED(sd_bus_message_close_container(m));
}

/* Every other record has its keys the other way round, and each has one that nobody knows. */
static void append_player(sd_bus_message *m, const struct fake_player *p, int turned)
{
    CHECKED(sd_bus_message_open_container(m, 'a', "{sv}"));
    for (int i = 0; i < 8; i++)
        switch (turned ? 7 - i : i) {
        case 0:
            if (fake.door->text_slot)
                CHECKED(sd_bus_message_append(m, "{sv}", "slot", "s", "1"));
            else
                CHECKED(sd_bus_message_append(m, "{sv}", "slot", "u", p->slot));
            break;
        case 1: CHECKED(sd_bus_message_append(m, "{sv}", "away", "b", p->away)); break;
        case 2: CHECKED(sd_bus_message_append(m, "{sv}", "color", "u", p->color)); break;
        case 3: CHECKED(sd_bus_message_append(m, "{sv}", "a-new-key", "(ss)", "x", "y")); break;
        case 4: CHECKED(sd_bus_message_append(m, "{sv}", "name", "s", p->name)); break;
        case 5: CHECKED(sd_bus_message_append(m, "{sv}", "shared", "b", p->shared)); break;
        case 6: CHECKED(sd_bus_message_append(m, "{sv}", "id", "s", p->id)); break;
        case 7: CHECKED(sd_bus_message_append(m, "{sv}", "avatar", "s", p->avatar)); break;
        }
    CHECKED(sd_bus_message_close_container(m));
}

static void append_players(sd_bus_message *m)
{
    struct door *door = fake.door;
    const uint32_t swapped = (uint32_t)atomic_exchange(&door->swapped, 0);
    CHECKED(sd_bus_message_open_container(m, 'a', "a{sv}"));
    for (int i = 0; i < door->player_count; i++)
        if (!swapped || door->players[i].slot != swapped)
            append_player(m, &door->players[i], i & 1);
    CHECKED(sd_bus_message_close_container(m));
    if (swapped || door->changes > 0)
        door->do_players = 1;
    if (door->changes > 0)
        door->changes--;
}

static void append_files(sd_bus_message *m, const char *id)
{
    struct door *door = fake.door;
    CHECKED(sd_bus_message_open_container(m, 'a', "(sh)"));
    for (int i = 0; i < 8; i++) {
        if (strcmp(door->roms[i].id, id) != 0)
            continue;
        for (uint32_t j = 0; j < door->roms[i].members; j++) {
            char name[300], text[340];
            int fd = -1, ends[2] = {-1, -1};
            snprintf(name, sizeof name, "track %u.bin", j);
            if (j == 0)
                snprintf(name, sizeof name, "%s", door->first[0] ? door->first : "Game.cue");
            else if (door->name[0])
                snprintf(name, sizeof name, "%s", door->name);
            if (door->pipe) {
                if (pipe(ends) == 0)
                    fd = ends[0];
            } else {
                snprintf(text, sizeof text, "/dev/shm/ruya-fake-%d", getpid());
                fd = open(text, O_RDWR | O_CREAT | O_TRUNC, 0600);
                unlink(text);
                snprintf(text, sizeof text, "%u of %s", j, id);
                if (write(fd, text, strlen(text)) < 0)
                    exit(1);
            }
            CHECKED(sd_bus_message_append(m, "(sh)", name, fd));
            close(fd);
            close(ends[1]);
        }
    }
    CHECKED(sd_bus_message_close_container(m));
}

static void answer_call(sd_bus_message *call, enum method method)
{
    struct door *door = fake.door;
    const char *word = "ok", *text = NULL;
    sd_bus_message *m = NULL;
    uint32_t offset = 0, limit = 0;
    int ok;
    if (door->on[method].times != 0) {
        word = door->on[method].word;
        if (door->on[method].times > 0)
            door->on[method].times--;
    }
    if (word[0] == '!') {
        char name[80];
        snprintf(name, sizeof name, "org.freedesktop.DBus.Error.%s", word + 1);
        CHECKED(sd_bus_reply_method_errorf(call, name, "as told"));
        return;
    }
    if (method < GET_PLAYERS)
        CHECKED(sd_bus_message_read(call, "s", &text));
    if (method == LIST_ROMS) {
        CHECKED(sd_bus_message_read(call, "uu", &offset, &limit));
        if (strcmp(text, "held") != 0 && !door->allowed)
            word = "not-allowed";
    }
    if (method == REQUEST && strcmp(word, "ok") == 0 && fake.open[0])
        word = "busy";
    if (method == CANCEL && strcmp(word, "ok") == 0) {
        if (strcmp(text, fake.open) == 0)
            fake.open[0] = '\0';
        else
            word = "not-allowed";
        door->withdrawn += word[0] == 'o';
    }
    ok = strcmp(word, "ok") == 0;
    CHECKED(sd_bus_message_new_method_return(call, &m));
    CHECKED(sd_bus_message_append(m, "s", word));
    if (method == LIST_ROMS) {
        if (ok)
            append_list(m, text, offset, limit);
        else
            CHECKED(sd_bus_message_append(m, "aa{sv}", 0));
    } else if (method == OPEN_ROM) {
        if (ok)
            append_files(m, text);
        else
            CHECKED(sd_bus_message_append(m, "a(sh)", 0));
    } else if (method == GET_PLAYERS) {
        if (ok)
            append_players(m);
        else
            CHECKED(sd_bus_message_append(m, "aa{sv}", 0));
    } else if (method == REQUEST) {
        char id[40] = "";
        if (ok)
            snprintf(id, sizeof id, REQUEST_ID "%x", ++fake.questions & 15);
        if (ok)
            snprintf(fake.open, sizeof fake.open, "%s", id);
        CHECKED(sd_bus_message_append(m, "s", id));
    }
    CHECKED(sd_bus_send(NULL, m, NULL));
    sd_bus_message_unref(m);
}

/* What was asked, for the test to look at. */
static void read_request(sd_bus_message *m)
{
    struct door *door = fake.door;
    const char *text = NULL, *key = NULL;
    CHECKED(sd_bus_message_read(m, "s", &text));
    snprintf(door->scope, sizeof door->scope, "%s", text);
    door->sha1_count = 0;
    CHECKED(sd_bus_message_enter_container(m, 'a', "{sv}"));
    while (sd_bus_message_enter_container(m, 'e', "sv") > 0) {
        CHECKED(sd_bus_message_read(m, "s", &key));
        if (strcmp(key, "sha1s") == 0) {
            CHECKED(sd_bus_message_enter_container(m, 'v', "as"));
            CHECKED(sd_bus_message_enter_container(m, 'a', "s"));
            while (sd_bus_message_read(m, "s", &text) > 0 && door->sha1_count < 17)
                snprintf(door->asked_sha1s[door->sha1_count++], 48, "%s", text);
            CHECKED(sd_bus_message_exit_container(m));
            CHECKED(sd_bus_message_exit_container(m));
        } else {
            CHECKED(sd_bus_message_skip(m, "v"));
        }
        CHECKED(sd_bus_message_exit_container(m));
    }
    CHECKED(sd_bus_message_exit_container(m));
}

static int waiting(enum method method)
{
    int n = 0;
    while (n < 3 && fake.waiting[method][n])
        n++;
    return n;
}

static void hold_call(sd_bus_message *call, enum method method)
{
    const int n = waiting(method);
    fake.waiting[method][n] = sd_bus_message_ref(call);
}

static int on_call(sd_bus_message *call, void *arg, void *error)
{
    struct door *door = fake.door;
    const char *member = sd_bus_message_get_member(call);
    (void)arg, (void)error;
    for (int i = 0; i < METHODS; i++) {
        if (!member || strcmp(member, method_names[i]) != 0)
            continue;
        snprintf(fake.client, sizeof fake.client, "%s", sd_bus_message_get_sender(call));
        if (i == REQUEST) {
            read_request(call);
            CHECKED(sd_bus_message_rewind(call, 1));
        }
        door->on[i].at[door->on[i].calls & 255] = ms_now();
        door->on[i].beside[door->on[i].calls & 255] = waiting(i);
        door->on[i].calls++;
        if (door->on[i].hang || door->on[i].slow_ms || (i == OPEN_ROM && door->do_restart))
            hold_call(call, i);
        else
            answer_call(call, i);
        return 1;
    }
    return 0;
}

static void send_signal(const char *interface, const char *member)
{
    struct door *door = fake.door;
    sd_bus *from = fake.bus;
    sd_bus_message *m = NULL;
    if (door->stranger)
        CHECKED(sd_bus_open_system(&from));
    CHECKED(sd_bus_message_new_signal(from, &m, "/org/ruyaos/Platform1", interface, member));
    CHECKED(sd_bus_message_set_destination(m, fake.client));
    if (strcmp(member, "RomAccessResponse") == 0) {
        char id[40];
        snprintf(id, sizeof id, REQUEST_ID "%x", fake.questions & 15);
        CHECKED(sd_bus_message_append(m, "ss", id, door->answer));
        CHECKED(sd_bus_message_open_container(m, 'a', "s"));
        for (int i = 0; i < 4 && door->answer_ids[i][0]; i++)
            CHECKED(sd_bus_message_append(m, "s", door->answer_ids[i]));
        CHECKED(sd_bus_message_close_container(m));
        if (!door->stranger)
            fake.open[0] = '\0';
    }
    if (strcmp(member, "Stopping") == 0)
        CHECKED(sd_bus_message_append(m, "u", (uint32_t)door->stopping_ms));
    if (strcmp(member, "Resume") == 0)
        CHECKED(sd_bus_message_append(m, "t", (uint64_t)door->frozen_ms));
    CHECKED(sd_bus_send(from, m, NULL));
    CHECKED(sd_bus_flush(from));
    door->stranger = 0;
    sd_bus_message_unref(m);
}

static void open_bus(void)
{
    CHECKED(sd_bus_open_system(&fake.bus));
    CHECKED(sd_bus_add_object(fake.bus, NULL, "/org/ruyaos/Platform1", on_call, NULL));
}

/* What waits is never answered, and no question is known any more. */
static void forget(void)
{
    memset(fake.waiting, 0, sizeof fake.waiting);
    fake.open[0] = '\0';
}

static int may_answer(enum method method)
{
    struct door *door = fake.door;
    return fake.waiting[method][0] && !door->on[method].hang &&
           ms_now() >= door->on[method].at[(door->on[method].calls - 1) & 255] + door->on[method].slow_ms;
}

static void run_door(struct door *door, int come)
{
    prctl(PR_SET_PDEATHSIG, SIGKILL);
    fake.door = door;
    open_bus();
    door->do_come = come;
    for (;;) {
        int r = sd_bus_process(fake.bus, NULL);
        fake_check(r, "sd_bus_process");
        if (r > 0)
            continue;
        if (door->do_come) {
            CHECKED(sd_bus_request_name(fake.bus, "org.ruyaos.Platform1", 0));
            door->do_come = 0;
        }
        if (door->do_leave) {
            forget();
            CHECKED(sd_bus_release_name(fake.bus, "org.ruyaos.Platform1"));
            door->do_leave = 0;
        }
        for (int i = 0; i < METHODS; i++)
            while (may_answer(i)) {
                sd_bus_message *call = fake.waiting[i][0];
                const int stop = atomic_exchange(&door->stop_ms, 0);
                memmove(fake.waiting[i], fake.waiting[i] + 1, 3 * sizeof(sd_bus_message *));
                fake.waiting[i][3] = NULL;
                if (stop)
                    kill(getppid(), SIGSTOP);
                answer_call(call, i);
                sd_bus_message_unref(call);
                sd_bus_flush(fake.bus);
                if (stop) {
                    usleep((useconds_t)stop * 1000);
                    kill(getppid(), SIGCONT);
                }
                if (i == OPEN_ROM && door->do_restart) {
                    forget();
                    sd_bus_flush_close_unref(fake.bus);
                    open_bus();
                    CHECKED(sd_bus_request_name(fake.bus, "org.ruyaos.Platform1", 0));
                    door->do_restart = 0;
                }
            }
        if (door->do_held) {
            send_signal("org.ruyaos.Platform1.Roms", "HeldChanged");
            door->do_held = 0;
        }
        if (door->do_players) {
            send_signal("org.ruyaos.Platform1.Players", "PlayersChanged");
            door->do_players = 0;
        }
        if (door->do_background) {
            send_signal("org.ruyaos.Platform1.Lifecycle", "Background");
            door->do_background = 0;
        }
        if (door->do_resume) {
            send_signal("org.ruyaos.Platform1.Lifecycle", "Resume");
            door->do_resume = 0;
        }
        if (door->do_stopping) {
            send_signal("org.ruyaos.Platform1.Lifecycle", "Stopping");
            door->do_stopping = 0;
        }
        if (door->do_answer) {
            send_signal("org.ruyaos.Platform1.Roms", "RomAccessResponse");
            door->do_answer = 0;
        }
        sd_bus_wait(fake.bus, 3000);
    }
}

/* A bus of its own in `folder`, which the library takes for the system bus. */
static void start_bus(const char *folder)
{
    char file[4200], path[4200], address[4300], config[4300];
    struct sockaddr_un at = {.sun_family = AF_UNIX};
    FILE *f;
    snprintf(file, sizeof file, "%s/bus.conf", folder);
    snprintf(path, sizeof path, "%s/bus", folder);
    snprintf(address, sizeof address, "unix:path=%s", path);
    f = strlen(path) < sizeof at.sun_path ? fopen(file, "w") : NULL;
    if (!f) {
        fprintf(stderr, "fake door: cannot make a bus in %s (its name may be too long)\n", folder);
        exit(1);
    }
    /* The console's bus passes 253 fds in one message; dbus-daemon alone would pass 16. */
    fprintf(f, "<!DOCTYPE busconfig PUBLIC \"-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN\"\n"
               " \"http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd\">\n"
               "<busconfig><type>session</type><listen>%s</listen><policy context=\"default\"><allow send_destination=\"*\" eavesdrop=\"true\"/>"
               "<allow eavesdrop=\"true\"/><allow own=\"*\"/></policy><limit name=\"max_message_unix_fds\">253</limit></busconfig>\n", address);
    fclose(f);
    snprintf(config, sizeof config, "--config-file=%s", file);
    if (fork() == 0) {
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        execlp("dbus-daemon", "dbus-daemon", config, "--nofork", (char *)NULL);
        perror("dbus-daemon (Fedora: dbus-daemon; Ubuntu: dbus)");
        exit(1);
    }
    /* Until it listens. */
    for (int i = 0, there = 0; !there; i++) {
        int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
        memcpy(at.sun_path, path, strlen(path) + 1);
        there = connect(fd, (struct sockaddr *)&at, sizeof at) == 0;
        close(fd);
        if (i == 1000) {
            fprintf(stderr, "fake door: no bus after 10 s\n");
            exit(1);
        }
        if (!there)
            usleep(10000);
    }
    setenv("DBUS_SYSTEM_BUS_ADDRESS", address, 1);
}

/* Before the library's first ask. With `come` the service is on the bus when this returns. */
static struct door *start_door(const char *folder, int come)
{
    struct door *door = mmap(NULL, sizeof *door, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    pid_t pid;
    if (door == MAP_FAILED)
        exit(1);
    start_bus(folder);
    door->do_come = 1;
    pid = fork();
    if (pid == 0)
        run_door(door, come);
    while (come && door->do_come) {
        if (waitpid(pid, NULL, WNOHANG) != 0)
            exit(1); /* it said why */
        usleep(1000);
    }
    return door;
}

#endif
