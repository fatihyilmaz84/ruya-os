/* SPDX-License-Identifier: CC0-1.0 */
#include "door.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define PLATFORM "org.ruyaos.Platform1"
#define PLATFORM_PATH "/org/ruyaos/Platform1"
#define ROMS "org.ruyaos.Platform1.Roms"

/* A request ends as cancelled after 600 s on the console; this waits a little longer. */
#define RESPONSE_WAIT_S 660
#define WAIT_US 100000

/* The outcome of our request, from RomAccessResponse. */
struct response {
    const char *request; /* ours, to tell our answer from nothing else */
    char *status;        /* NULL until it came */
    char id[33];         /* the first ROM it granted */
};

static int valid_id(const char *s)
{
    size_t n = 0;
    for (; s[n]; n++)
        if (!((s[n] >= '0' && s[n] <= '9') || (s[n] >= 'a' && s[n] <= 'f')))
            return 0;
    return n == 32;
}

static void say(char *message, size_t cap, const char *text)
{
    snprintf(message, cap, "%s", text);
}

/* Says why a call answered something other than "ok". "rate-limited" and "busy" are the console
 * asking the app to wait (the per-instance budget Register, ListRoms, OpenRom and SaveDone share, an
 * open request): they say so, and `fallback` is for every other status. */
static void refused(const char *status, const char *fallback, char *message, size_t cap)
{
    if (strcmp(status, "rate-limited") == 0 || strcmp(status, "busy") == 0)
        say(message, cap, "The console is busy; try again shortly.");
    else
        say(message, cap, fallback);
}

/* Says why a call failed, telling "no service" apart. */
static void call_failed(const sd_bus_error *error, char *message, size_t cap)
{
    if (sd_bus_error_has_name(error, SD_BUS_ERROR_SERVICE_UNKNOWN) ||
        sd_bus_error_has_name(error, SD_BUS_ERROR_NAME_HAS_NO_OWNER))
        say(message, cap, "The console's game service is not running, so there is no game to play.");
    else
        say(message, cap, "The console did not answer, so there is no game to play.");
}

/* RomAccessResponse(request, status, roms): ours only. `roms` holds the ids this instance got. */
static int on_response(sd_bus_message *m, void *userdata, sd_bus_error *ret_error)
{
    struct response *resp = userdata;
    const char *request = NULL, *status = NULL, *id = NULL;
    (void)ret_error;
    if (sd_bus_message_read(m, "ss", &request, &status) < 0)
        return 0;
    if (!resp->request || strcmp(request, resp->request) != 0 || resp->status)
        return 0;
    resp->status = strdup(status);
    if (sd_bus_message_enter_container(m, 'a', "s") >= 0 && sd_bus_message_read(m, "s", &id) > 0 && id &&
        valid_id(id))
        snprintf(resp->id, sizeof resp->id, "%s", id);
    return 0;
}

/* The whole of `fd` into `rom` (at most DOOR_MAX_BYTES; `*too_big` when there is more). -1 when it
 * cannot be read. Shared by the door's fd and by door_file. */
static int read_whole(int fd, struct door_rom *rom, int *too_big)
{
    size_t got = 0;
    ssize_t n = 0;
    char more;
    while (got < DOOR_MAX_BYTES && (n = pread(fd, rom->bytes + got, DOOR_MAX_BYTES - got, (off_t)got)) > 0)
        got += (size_t)n;
    if (n < 0)
        return -1;
    if (got == DOOR_MAX_BYTES && pread(fd, &more, 1, (off_t)got) > 0)
        *too_big = 1; /* one byte more than CHIP-8 can hold */
    rom->len = got;
    return 0;
}

/* OpenRom(id, max_fds): the one member, read whole from its fd while the reply holds it. */
static int open_rom(sd_bus *bus, const char *id, struct door_rom *rom, char *message, size_t cap)
{
    sd_bus_message *reply = NULL;
    sd_bus_error error = SD_BUS_ERROR_NULL;
    const char *status = NULL, *name = NULL;
    int fd = -1, members = 0, r, too_big = 0, unreadable = 0;

    r = sd_bus_call_method(bus, PLATFORM, PLATFORM_PATH, ROMS, "OpenRom", &error, &reply, "su", id,
                           (uint32_t)DOOR_MAX_FDS);
    if (r >= 0)
        r = sd_bus_message_read(reply, "s", &status);
    if (r < 0) {
        call_failed(&error, message, cap);
        goto fail;
    }
    if (strcmp(status, "ok") != 0) {
        refused(status, "The console did not give this app that game.", message, cap);
        goto fail;
    }
    r = sd_bus_message_enter_container(reply, 'a', "(sh)");
    while (r >= 0 && (r = sd_bus_message_read(reply, "(sh)", &name, &fd)) > 0) {
        if (members++ == 0) {
            if (read_whole(fd, rom, &too_big) < 0)
                unreadable = 1;
        }
    }
    if (r < 0 || unreadable) {
        say(message, cap, "The game could not be read.");
        goto fail;
    }
    if (members != 1) {
        say(message, cap, "That is not a single CHIP-8 file, so it cannot be played.");
        goto fail;
    }
    if (too_big) {
        say(message, cap, "That game is too big for CHIP-8 (3584 bytes at most).");
        goto fail;
    }
    if (rom->len == 0) {
        say(message, cap, "That game is empty.");
        goto fail;
    }
    snprintf(rom->id, sizeof rom->id, "%s", id);
    sd_bus_error_free(&error);
    sd_bus_message_unref(reply); /* closes the message's fds */
    return 0;
fail:
    sd_bus_error_free(&error);
    sd_bus_message_unref(reply);
    return 1;
}

int door_file(const char *path, struct door_rom *rom, char *message, size_t cap)
{
    int too_big = 0, r, err, fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        snprintf(message, cap, "Cannot open %s: %s.", path, strerror(errno));
        return 1;
    }
    r = read_whole(fd, rom, &too_big);
    err = errno; /* before close() can change it */
    close(fd);
    if (r < 0) {
        snprintf(message, cap, "Cannot read %s: %s.", path, strerror(err));
        return 1;
    }
    if (too_big) {
        say(message, cap, "That game is too big for CHIP-8 (3584 bytes at most).");
        return 1;
    }
    if (rom->len == 0) {
        say(message, cap, "That game is empty.");
        return 1;
    }
    return 0;
}

/* What this client uses of a record. */
struct record {
    char id[33], system[33], sha1[41], title[256];
};

/* One value "s" of a record's dict; the string is copied into `out` (cap bytes). */
static int read_string_value(sd_bus_message *m, char *out, size_t cap)
{
    const char *s = NULL;
    int r = sd_bus_message_read(m, "v", "s", &s);
    if (r >= 0)
        snprintf(out, cap, "%s", s);
    return r;
}

/* The value of "hashes", a{ss}: its "sha1". */
static int read_sha1(sd_bus_message *m, char *out, size_t cap)
{
    const char *algorithm = NULL, *hex = NULL;
    int r = sd_bus_message_enter_container(m, 'v', "a{ss}");
    if (r >= 0)
        r = sd_bus_message_enter_container(m, 'a', "{ss}");
    while (r >= 0 && (r = sd_bus_message_read(m, "{ss}", &algorithm, &hex)) > 0)
        if (strcmp(algorithm, "sha1") == 0)
            snprintf(out, cap, "%s", hex);
    if (r >= 0)
        r = sd_bus_message_exit_container(m);
    return r < 0 ? r : sd_bus_message_exit_container(m);
}

/* One record, a{sv}: the keys of struct record; the others are skipped. */
static int read_record(sd_bus_message *m, struct record *rec)
{
    int r = sd_bus_message_enter_container(m, 'a', "{sv}");
    if (r < 0)
        return r;
    memset(rec, 0, sizeof *rec);
    while ((r = sd_bus_message_enter_container(m, 'e', "sv")) > 0) {
        const char *key = NULL;
        r = sd_bus_message_read(m, "s", &key);
        if (r < 0)
            return r;
        if (strcmp(key, "id") == 0)
            r = read_string_value(m, rec->id, sizeof rec->id);
        else if (strcmp(key, "system") == 0)
            r = read_string_value(m, rec->system, sizeof rec->system);
        else if (strcmp(key, "title") == 0)
            r = read_string_value(m, rec->title, sizeof rec->title);
        else if (strcmp(key, "hashes") == 0)
            r = read_sha1(m, rec->sha1, sizeof rec->sha1);
        else
            r = sd_bus_message_skip(m, "v");
        if (r < 0 || (r = sd_bus_message_exit_container(m)) < 0)
            return r;
    }
    if (r < 0)
        return r;
    return sd_bus_message_exit_container(m);
}

/* Reads the ROM with the entry id `wanted`, or (NULL) the first one of `system`, that this instance
 * holds: its record, then its bytes. 0, DOOR_NOTHING_HELD, or 1. */
static int open_held(sd_bus *bus, const char *system, const char *wanted, struct door_rom *rom, char *message,
                     size_t cap)
{
    sd_bus_message *reply = NULL;
    sd_bus_error error = SD_BUS_ERROR_NULL;
    const char *status = NULL;
    struct record rec;
    int r, found = 0, out = 1;

    /* One call for every record this instance holds (at most 256). */
    r = sd_bus_call_method(bus, PLATFORM, PLATFORM_PATH, ROMS, "ListRoms", &error, &reply, "suu", "held", 0u,
                           500u);
    if (r >= 0)
        r = sd_bus_message_read(reply, "s", &status);
    if (r < 0) {
        call_failed(&error, message, cap);
        goto out;
    }
    if (strcmp(status, "ok") != 0) {
        refused(status, "The console did not say which game this app was given.", message, cap);
        goto out;
    }
    r = sd_bus_message_enter_container(reply, 'a', "a{sv}");
    while (r >= 0 && !found && sd_bus_message_at_end(reply, 0) == 0) {
        r = read_record(reply, &rec);
        found = r >= 0 && valid_id(rec.id) && strcmp(wanted ? rec.id : rec.system, wanted ? wanted : system) == 0;
    }
    if (r < 0) {
        say(message, cap, "The console's answer could not be read.");
        goto out;
    }
    if (!found) {
        say(message, cap, "No CHIP-8 game was given to this app.");
        out = DOOR_NOTHING_HELD;
        goto out;
    }
    out = open_rom(bus, rec.id, rom, message, cap);
    snprintf(rom->sha1, sizeof rom->sha1, "%s", rec.sha1);
    snprintf(rom->title, sizeof rom->title, "%s", rec.title);
out:
    sd_bus_error_free(&error);
    sd_bus_message_unref(reply);
    return out;
}

int door_held(sd_bus *bus, const char *system, struct door_rom *rom, char *message, size_t cap)
{
    return open_held(bus, system, NULL, rom, message, cap);
}

int door_pick(sd_bus *bus, const char *system, door_keep_waiting keep, void *arg, struct door_rom *rom,
              char *message, size_t cap)
{
    sd_bus_message *call = NULL, *reply = NULL;
    sd_bus_error error = SD_BUS_ERROR_NULL;
    struct response resp = {NULL, NULL, ""};
    const char *status = NULL, *request = NULL;
    sd_bus_slot *slot = NULL;
    time_t deadline;
    int r, out = 1;

    /* The match first, so the answer cannot come before it. */
    r = sd_bus_match_signal(bus, &slot, PLATFORM, PLATFORM_PATH, ROMS, "RomAccessResponse", on_response,
                            &resp);
    if (r >= 0)
        r = sd_bus_message_new_method_call(bus, &call, PLATFORM, PLATFORM_PATH, ROMS, "RequestRomAccess");
    if (r >= 0)
        r = sd_bus_message_append(call, "sa{sv}", "pick", 1, "system", "s", system);
    if (r >= 0)
        r = sd_bus_call(bus, call, 0, &error, &reply);
    if (r >= 0)
        r = sd_bus_message_read(reply, "ss", &status, &request);
    if (r < 0) {
        call_failed(&error, message, cap);
        goto out;
    }
    if (strcmp(status, "ok") != 0) { /* not-allowed: not the signed-in profile; busy; ... */
        refused(status, "The console could not ask you for a game right now.", message, cap);
        goto out;
    }

    resp.request = request;
    deadline = time(NULL) + RESPONSE_WAIT_S;
    while (!resp.status && time(NULL) < deadline) {
        if (!keep(arg)) {
            /* Ours to withdraw: the card closes, the answer will be "cancelled". */
            sd_bus_call_method(bus, PLATFORM, PLATFORM_PATH, ROMS, "CancelRomAccess", NULL, NULL, "s", request);
            say(message, cap, "Stopped before a game was chosen.");
            goto out;
        }
        r = sd_bus_process(bus, NULL);
        if (r < 0) {
            say(message, cap, "The console went away while it waited for you to choose a game.");
            goto out;
        }
        if (r == 0)
            sd_bus_wait(bus, WAIT_US);
    }
    /* "cancelled" is every no (the player declined, a stored no, nothing to pick, the time ran
     * out, a profile switch or a lock): the door does not say which, so never store it as the
     * player's refusal; ask again when the player wants a game. */
    if (!resp.status || strcmp(resp.status, "ok") != 0 || !resp.id[0]) {
        say(message, cap, "No game was chosen, so there is nothing to play.");
        goto out;
    }
    /* The answer has only the id: the record has the SHA-1 the save is named by. */
    out = open_held(bus, system, resp.id, rom, message, cap) != 0;
out:
    free(resp.status);
    sd_bus_slot_unref(slot);
    sd_bus_error_free(&error);
    sd_bus_message_unref(reply);
    sd_bus_message_unref(call);
    return out;
}

/* HeldChanged (no arguments): this instance holds more now, so the held list is worth reading
 * again. The signal is addressed to our connection; sd-bus still wants the match to call us. */
static int on_held_changed(sd_bus_message *m, void *userdata, sd_bus_error *ret_error)
{
    (void)m;
    (void)ret_error;
    *(int *)userdata = 1;
    return 0;
}

static uint64_t now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
}

int door_held_wait(sd_bus *bus, const char *system, unsigned wait_ms, door_keep_waiting keep, void *arg,
                   struct door_rom *rom, char *message, size_t cap)
{
    sd_bus_slot *slot = NULL;
    int changed = 0, r;
    uint64_t deadline;

    /* The handler first: a record that binds between the match and the first read is read by it,
     * and one that binds after the read comes as a signal. */
    r = sd_bus_match_signal(bus, &slot, PLATFORM, PLATFORM_PATH, ROMS, "HeldChanged", on_held_changed, &changed);
    if (r < 0) {
        say(message, cap, "The console did not answer, so there is no game to play.");
        return 1;
    }
    deadline = now_ms() + wait_ms;
    r = door_held(bus, system, rom, message, cap);
    while (r == DOOR_NOTHING_HELD) {
        int processed;
        if (!keep(arg)) {
            r = 1; /* stopped: `message` is the last answer */
            break;
        }
        if (now_ms() >= deadline) {
            /* A signal that came during the last wait slice is still queued: take it before asking. */
            while (sd_bus_process(bus, NULL) > 0)
                ;
            if (changed)
                r = door_held(bus, system, rom, message, cap);
            break; /* otherwise no signal came: the caller asks the player */
        }
        processed = sd_bus_process(bus, NULL);
        if (processed < 0) {
            say(message, cap, "The console went away while it waited to give this app a game.");
            r = 1;
            break;
        }
        if (changed) {
            changed = 0;
            r = door_held(bus, system, rom, message, cap);
        } else if (processed == 0) {
            sd_bus_wait(bus, WAIT_US);
        }
    }
    sd_bus_slot_unref(slot);
    return r;
}
