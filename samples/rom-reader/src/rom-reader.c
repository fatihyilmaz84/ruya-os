/* SPDX-License-Identifier: CC0-1.0 */
/*
 * rom-reader: the smallest app that reads a ROM through the console's ROM door
 * (org.ruyaos.Platform1.Roms, experimental). It asks the player for one ROM of a system (or takes
 * the one it was started with), lists its record, opens it as read-only fds, prints each member's
 * name, size and SHA-1 read from its fd and checks them against the record, then makes the folder
 * an emulator core would open with ruya_rom_materialise_set() (the SDK's ruya-rom-set.c, copy it), and,
 * done with the set, closes its fds and removes that folder with ruya_rom_release_set(). Then it
 * opens the box art of every record that has some (its `art` token is not "") with OpenRomArt, up
 * to 32 covers a call, and prints each cover's size and SHA-1.
 * Without a service, without a bus, or when the player gives nothing, it says so and exits 0.
 *
 * It talks to the system bus, as an app does on a console (through its one permission,
 * --system-talk-name=org.ruyaos.Platform1). Off the console, `make test` points the system bus at
 * a private bus with the developer mock on it (DBUS_SYSTEM_BUS_ADDRESS).
 *
 *     rom-reader --pick <system>   ask the player to pick one ROM of <system> (a systems.toml id)
 *     rom-reader [--held]          read what this instance holds already (the ROM a player
 *                                  started it with), once; no argument is what the console and
 *                                  the Flatpak manifest run
 *
 * Exit status: 0, also when there is no ROM to read; 1 when a member does not read as its record
 * says or the folder could not be made or removed; 2 for a wrong command line.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include <systemd/sd-bus.h>

#include "ruya-rom-set.h"
#include "sha1.h"

#define PLATFORM "org.ruyaos.Platform1"
#define PLATFORM_PATH "/org/ruyaos/Platform1"
#define ROMS "org.ruyaos.Platform1.Roms"

/* A request ends as cancelled after 600 s on the console; this waits a little longer. */
#define RESPONSE_WAIT_S 660

/* The most entries one OpenRomArt takes. */
#define MAX_COVERS 32

/* One member as the record describes it. */
struct member {
    char *name;
    uint64_t size;
    char sha1[41];
};

/* One entry's record: the keys this app uses (ListRoms gives more: region, hashes, available). */
struct entry {
    char *id;
    char *title;
    char *system;
    uint32_t header; /* the bytes before the dump in a single file (a copier header), 0 for none */
    char *art; /* the box art's version token, "" for none: a cache of the cover is keyed by it */
    size_t n;
    struct member members[RUYA_ROM_MAX_MEMBERS];
};

/* The outcome of our request, from RomAccessResponse. */
struct response {
    const char *request; /* ours, to tell our answer from nothing else */
    char *status;        /* NULL until it came */
};

static void entry_free(struct entry *e)
{
    size_t i;
    free(e->id);
    free(e->title);
    free(e->system);
    free(e->art);
    for (i = 0; i < e->n; i++)
        free(e->members[i].name);
    memset(e, 0, sizeof *e);
}

/* Prints why a call failed, telling "no service" apart. */
static void call_failed(const char *what, const sd_bus_error *error, int r)
{
    if (sd_bus_error_has_name(error, SD_BUS_ERROR_SERVICE_UNKNOWN) ||
        sd_bus_error_has_name(error, SD_BUS_ERROR_NAME_HAS_NO_OWNER))
        printf("no Platform service: no ROM to read\n");
    else
        printf("%s failed (%s): no ROM to read\n", what, error->message ? error->message : strerror(-r));
}

static int on_response(sd_bus_message *m, void *userdata, sd_bus_error *ret_error)
{
    struct response *resp = userdata;
    const char *request = NULL, *status = NULL;
    (void)ret_error;
    if (sd_bus_message_read(m, "ss", &request, &status) < 0)
        return 0;
    if (resp->request && strcmp(request, resp->request) == 0 && !resp->status)
        resp->status = strdup(status); /* `roms` follows; ListRoms("held") lists them */
    return 0;
}

/* Asks the player for one ROM of `system`. 1 when access was granted, 0 when not (said why). */
static int request_pick(sd_bus *bus, const char *system)
{
    sd_bus_message *call = NULL, *reply = NULL;
    sd_bus_error error = SD_BUS_ERROR_NULL;
    struct response resp = {NULL, NULL};
    const char *status = NULL, *request = NULL;
    sd_bus_slot *slot = NULL;
    time_t deadline;
    int granted = 0;
    int r;

    /* The match first, so the answer cannot come before it. */
    r = sd_bus_match_signal(bus, &slot, PLATFORM, PLATFORM_PATH, ROMS, "RomAccessResponse",
                            on_response, &resp);
    if (r >= 0)
        r = sd_bus_message_new_method_call(bus, &call, PLATFORM, PLATFORM_PATH, ROMS,
                                           "RequestRomAccess");
    if (r >= 0)
        r = sd_bus_message_append(call, "sa{sv}", "pick", 1, "system", "s", system);
    if (r >= 0)
        r = sd_bus_call(bus, call, 0, &error, &reply);
    if (r >= 0)
        r = sd_bus_message_read(reply, "ss", &status, &request);
    if (r < 0) {
        call_failed("RequestRomAccess", &error, r);
        goto out;
    }
    printf("RequestRomAccess: %s\n", status);
    if (strcmp(status, "ok") != 0) { /* not-allowed: not the signed-in profile; busy; ... */
        printf("no ROM: the request was not opened\n");
        goto out;
    }

    resp.request = request;
    deadline = time(NULL) + RESPONSE_WAIT_S;
    while (!resp.status && time(NULL) < deadline) {
        r = sd_bus_process(bus, NULL);
        if (r < 0) {
            printf("lost the bus (%s): no ROM to read\n", strerror(-r));
            goto out;
        }
        if (r == 0)
            sd_bus_wait(bus, 1000000);
    }
    if (!resp.status) {
        printf("no answer within %d s: no ROM to read\n", RESPONSE_WAIT_S);
        goto out;
    }
    printf("RomAccessResponse: %s\n", resp.status);
    /* "cancelled" is every no (the player declined, a stored no, nothing to pick, the time ran
     * out, a profile switch or a lock): the door does not say which, so never store it as the
     * player's refusal; ask again when the player wants a game. */
    if (strcmp(resp.status, "ok") == 0)
        granted = 1;
    else
        printf("no ROM: the player gave none\n");
out:
    free(resp.status);
    sd_bus_slot_unref(slot);
    sd_bus_error_free(&error);
    sd_bus_message_unref(reply);
    sd_bus_message_unref(call);
    return granted;
}

/* One value "s" of the record's dict, copied. */
static int read_string_value(sd_bus_message *m, char **out)
{
    const char *s = NULL;
    int r = sd_bus_message_read(m, "v", "s", &s);
    if (r < 0)
        return r;
    free(*out);
    *out = strdup(s);
    return *out ? 0 : -ENOMEM;
}

/* A record's value of signature u. */
static int read_u32_value(sd_bus_message *m, uint32_t *out)
{
    return sd_bus_message_read(m, "v", "u", out);
}

/* The record's members: a(sta{ss}), (name, size, hashes). */
static int read_members(sd_bus_message *m, struct entry *e)
{
    int r = sd_bus_message_enter_container(m, 'v', "a(sta{ss})");
    if (r < 0)
        return r;
    r = sd_bus_message_enter_container(m, 'a', "(sta{ss})");
    if (r < 0)
        return r;
    while ((r = sd_bus_message_enter_container(m, 'r', "sta{ss}")) > 0) {
        const char *name = NULL;
        uint64_t size = 0;
        struct member *mem;
        if (e->n >= RUYA_ROM_MAX_MEMBERS)
            return -E2BIG;
        mem = &e->members[e->n++];
        r = sd_bus_message_read(m, "st", &name, &size);
        if (r < 0)
            return r;
        mem->name = strdup(name);
        mem->size = size;
        r = sd_bus_message_enter_container(m, 'a', "{ss}");
        if (r < 0)
            return r;
        while ((r = sd_bus_message_enter_container(m, 'e', "ss")) > 0) {
            const char *alg = NULL, *hex = NULL;
            r = sd_bus_message_read(m, "ss", &alg, &hex);
            if (r < 0)
                return r;
            if (strcmp(alg, "sha1") == 0)
                snprintf(mem->sha1, sizeof mem->sha1, "%s", hex);
            r = sd_bus_message_exit_container(m);
            if (r < 0)
                return r;
        }
        if (r < 0 || (r = sd_bus_message_exit_container(m)) < 0 ||
            (r = sd_bus_message_exit_container(m)) < 0)
            return r;
    }
    if (r < 0 || (r = sd_bus_message_exit_container(m)) < 0)
        return r;
    return sd_bus_message_exit_container(m);
}

/* One record, a{sv}: the keys this app uses; the others are skipped. */
static int read_record(sd_bus_message *m, struct entry *e)
{
    int r = sd_bus_message_enter_container(m, 'a', "{sv}");
    if (r < 0)
        return r;
    while ((r = sd_bus_message_enter_container(m, 'e', "sv")) > 0) {
        const char *key = NULL;
        r = sd_bus_message_read(m, "s", &key);
        if (r < 0)
            return r;
        if (strcmp(key, "id") == 0)
            r = read_string_value(m, &e->id);
        else if (strcmp(key, "title") == 0)
            r = read_string_value(m, &e->title);
        else if (strcmp(key, "system") == 0)
            r = read_string_value(m, &e->system);
        else if (strcmp(key, "art") == 0)
            r = read_string_value(m, &e->art);
        else if (strcmp(key, "header") == 0)
            r = read_u32_value(m, &e->header);
        else if (strcmp(key, "members") == 0)
            r = read_members(m, e);
        else
            r = sd_bus_message_skip(m, "v");
        if (r < 0 || (r = sd_bus_message_exit_container(m)) < 0)
            return r;
    }
    if (r < 0)
        return r;
    return sd_bus_message_exit_container(m);
}

/* ListRoms("held"): what this instance holds now, one page (it holds at most 256). The number of
 * entries read into `*entries`, or -1 after saying why. */
static int list_held(sd_bus *bus, struct entry **entries)
{
    sd_bus_message *reply = NULL;
    sd_bus_error error = SD_BUS_ERROR_NULL;
    const char *status = NULL;
    struct entry *list = NULL;
    int n = -1, r;

    *entries = NULL;
    r = sd_bus_call_method(bus, PLATFORM, PLATFORM_PATH, ROMS, "ListRoms", &error, &reply, "suu",
                           "held", 0u, 500u);
    if (r >= 0)
        r = sd_bus_message_read(reply, "s", &status);
    if (r < 0) {
        call_failed("ListRoms", &error, r);
        goto out;
    }
    if (strcmp(status, "ok") != 0) {
        printf("ListRoms(held): %s: no ROM to read\n", status);
        goto out;
    }
    r = sd_bus_message_enter_container(reply, 'a', "a{sv}");
    n = 0;
    while (r >= 0 && sd_bus_message_at_end(reply, 0) == 0) {
        struct entry *more = realloc(list, (size_t)(n + 1) * sizeof *list);
        if (!more) {
            r = -ENOMEM;
            break;
        }
        list = more;
        memset(&list[n], 0, sizeof list[n]);
        r = read_record(reply, &list[n]);
        n++;
    }
    if (r < 0) {
        printf("ListRoms(held): a record I cannot read (%s)\n", strerror(-r));
        while (n > 0)
            entry_free(&list[--n]);
        free(list);
        list = NULL;
        n = -1;
        goto out;
    }
    printf("ListRoms(held): ok, %d entries\n", n);
    *entries = list;
out:
    sd_bus_error_free(&error);
    sd_bus_message_unref(reply);
    return n;
}

/* OpenRom(id, max_fds): its fds, each duplicated before the reply goes (the message owns its own), with
 * close-on-exec set. The number of members, or -1 after saying why. */
static int open_rom(sd_bus *bus, const char *id, struct ruya_rom_member *out, char **names)
{
    sd_bus_message *reply = NULL;
    sd_bus_error error = SD_BUS_ERROR_NULL;
    const char *status = NULL, *name = NULL;
    int fd = -1, n = 0, r;

    /* The most fds this connection takes in one message: sd-bus has no limit of its own, so the
     * largest set there is (128). With libdbus or QtDBus it is 16 until the app raises it. */
    r = sd_bus_call_method(bus, PLATFORM, PLATFORM_PATH, ROMS, "OpenRom", &error, &reply, "su", id,
                           (uint32_t)RUYA_ROM_MAX_MEMBERS);
    if (r >= 0)
        r = sd_bus_message_read(reply, "s", &status);
    if (r < 0) {
        call_failed("OpenRom", &error, r);
        n = -1;
        goto out;
    }
    printf("OpenRom %s: %s\n", id, status);
    if (strcmp(status, "ok") != 0) {
        n = -1;
        goto out;
    }
    r = sd_bus_message_enter_container(reply, 'a', "(sh)");
    while (r >= 0 && (r = sd_bus_message_read(reply, "(sh)", &name, &fd)) > 0) {
        if (n >= RUYA_ROM_MAX_MEMBERS) {
            r = -E2BIG;
            break;
        }
        names[n] = strdup(name); /* before the fd: a failure here leaves none to close */
        if (!names[n]) {
            r = -ENOMEM;
            break;
        }
        out[n].name = names[n];
        out[n].fd = fcntl(fd, F_DUPFD_CLOEXEC, 3);
        if (out[n].fd < 0) {
            r = -errno;
            free(names[n]);
            break;
        }
        n++;
    }
    if (r < 0) {
        printf("OpenRom %s: a reply I cannot read (%s)\n", id, strerror(-r));
        while (n > 0) {
            n--;
            close(out[n].fd);
            free(names[n]);
        }
        n = -1;
    }
out:
    sd_bus_error_free(&error);
    sd_bus_message_unref(reply); /* closes the message's fds; ours stay */
    return n;
}

/* OpenRomArt(ids) for the entries from `*at` on whose record has art, up to MAX_COVERS of them, and
 * `*at` moved past them; prints each cover's size and SHA-1, read from its fd. The fds belong to
 * the reply: this reads them before it goes; duplicate one to keep it. */
static void read_some_covers(sd_bus *bus, const struct entry *entries, int n, int *at)
{
    sd_bus_message *call = NULL, *reply = NULL;
    sd_bus_error error = SD_BUS_ERROR_NULL;
    const char *status = NULL, *id, *token;
    int asked = 0, got = 0, fd, r;

    r = sd_bus_message_new_method_call(bus, &call, PLATFORM, PLATFORM_PATH, ROMS, "OpenRomArt");
    if (r >= 0)
        r = sd_bus_message_open_container(call, 'a', "s");
    for (; r >= 0 && *at < n && asked < MAX_COVERS; (*at)++) {
        if (entries[*at].art && entries[*at].art[0] != '\0') {
            r = sd_bus_message_append(call, "s", entries[*at].id);
            asked++;
        }
    }
    if (r >= 0 && asked == 0)
        goto out;
    if (r >= 0)
        r = sd_bus_message_close_container(call);
    if (r >= 0)
        r = sd_bus_call(bus, call, 0, &error, &reply);
    if (r >= 0)
        r = sd_bus_message_read(reply, "s", &status);
    if (r < 0) {
        call_failed("OpenRomArt", &error, r);
        *at = n;
        goto out;
    }
    r = sd_bus_message_enter_container(reply, 'a', "(ssh)");
    while (r >= 0 && (r = sd_bus_message_read(reply, "(ssh)", &id, &token, &fd)) > 0) {
        char hex[41];
        uint64_t size = 0;
        int err = sha1_fd(fd, 0, hex, &size);
        if (err != 0)
            printf("box art %s: cannot read (%s)\n", id, strerror(err));
        else
            printf("box art %s: %llu bytes, sha1 %s (token %s)\n", id, (unsigned long long)size,
                   hex, token);
        got++;
    }
    if (r < 0)
        printf("OpenRomArt: a reply I cannot read (%s)\n", strerror(-r));
    else
        printf("OpenRomArt: %s, %d of %d covers\n", status, got, asked);
out:
    sd_bus_error_free(&error);
    sd_bus_message_unref(call);
    sd_bus_message_unref(reply); /* closes its fds */
}

/* The entries' box art, in as few calls as it takes: only entries whose record has a token are
 * asked for, and the reply names each cover's entry, because one that has gone since is left out.
 * A cover is optional (none fetched yet, artwork off, offline), so no cover is never an error here.
 * A cache of the pictures is keyed by the token that came with each. A new cover has a new token,
 * which an app sees when it reads ListRoms again (Roms sends no signal for it). Left out here: after
 * "busy" or "rate-limited" an app asks for the same entries again after a pause. */
static void read_covers(sd_bus *bus, const struct entry *entries, int n)
{
    int at = 0;
    while (at < n)
        read_some_covers(bus, entries, n, &at);
}

/* Reads the entry: each member from its fd, against the record; then the folder a core opens, and
 * each member read through it by its name. 0, or 1 when something did not match or failed. */
static int read_entry(sd_bus *bus, const struct entry *e)
{
    struct ruya_rom_member members[RUYA_ROM_MAX_MEMBERS];
    char *names[RUYA_ROM_MAX_MEMBERS];
    char path[4096], folder[4096];
    int n, i, bad = 0, err;
    char *slash;

    printf("entry %s: %s (%s), %zu members\n", e->id, e->title ? e->title : "?",
           e->system ? e->system : "?", e->n);
    if (e->header)
        printf("the dump starts after a header of %u bytes\n", (unsigned)e->header);
    n = open_rom(bus, e->id, members, names);
    if (n < 0)
        return 1;
    for (i = 0; i < n; i++) {
        char hex[41];
        uint64_t size = 0;
        const struct member *rec = (size_t)i < e->n ? &e->members[i] : NULL;
        /* The record's hashes are of the dump: a single file's bytes after its header (a set has
         * none, so `header` is 0). The fd is the whole file. */
        err = sha1_fd(members[i].fd, e->header, hex, &size);
        if (err != 0) {
            printf("member %s: cannot read (%s)\n", members[i].name, strerror(err));
            bad = 1;
            continue;
        }
        if (rec && rec->name && strcmp(rec->name, members[i].name) == 0 && rec->size == size &&
            strcmp(rec->sha1, hex) == 0) {
            printf("member %s: %llu bytes, sha1 %s, as the record says\n", members[i].name,
                   (unsigned long long)size, hex);
        } else {
            printf("member %s: %llu bytes, sha1 %s, NOT as the record says\n", members[i].name,
                   (unsigned long long)size, hex);
            bad = 1;
        }
    }
    if ((size_t)n != e->n) {
        printf("OpenRom gave %d members, the record lists %zu\n", n, e->n);
        bad = 1;
    }

    /* What an emulator core opens: the first member, by path, in a folder of links. */
    err = ruya_rom_materialise_set(e->id, members, (size_t)n, path, sizeof path);
    if (err < 0) {
        printf("cannot make the folder: %s\n", strerror(-err));
        bad = 1;
    } else {
        printf("open this: %s\n", path);
        snprintf(folder, sizeof folder, "%s", path);
        slash = strrchr(folder, '/');
        if (slash)
            *slash = '\0';
        /* A descriptor names its files by these names: each opens in the folder (a core resolves
         * them the same way, against the folder of the path it was given, never a canonical one). */
        for (i = 0; i < n; i++) {
            char by_name[8192], hex[41], want[41];
            uint64_t size = 0, want_size = 0;
            int fd;
            snprintf(by_name, sizeof by_name, "%s/%s", folder, members[i].name);
            fd = open(by_name, O_RDONLY | O_CLOEXEC);
            if (fd < 0 || sha1_fd(fd, 0, hex, &size) != 0 ||
                sha1_fd(members[i].fd, 0, want, &want_size) != 0 || strcmp(hex, want) != 0) {
                printf("through the folder: %s does not read as its fd\n", members[i].name);
                bad = 1;
            } else {
                printf("through the folder: %s reads as its fd\n", members[i].name);
            }
            if (fd >= 0)
                close(fd);
        }
    }

    /* A game would keep the set while it plays; this sample is done with it. */
    err = ruya_rom_release_set(e->id, members, (size_t)n);
    if (err < 0) {
        printf("cannot remove the folder: %s\n", strerror(-err));
        bad = 1;
    } else {
        printf("released: the fds are closed, the folder is removed\n");
    }
    for (i = 0; i < n; i++)
        free(names[i]);
    return bad;
}

int main(int argc, char **argv)
{
    sd_bus *bus = NULL;
    struct entry *entries = NULL;
    int n, i, status = 0, r;

    setvbuf(stdout, NULL, _IOLBF, 0);
    if (!(argc == 1 || (argc == 2 && strcmp(argv[1], "--held") == 0) ||
          (argc == 3 && strcmp(argv[1], "--pick") == 0))) {
        fprintf(stderr, "usage: rom-reader [--held] | --pick <system>\n");
        return 2;
    }
    r = sd_bus_open_system(&bus);
    if (r < 0) {
        printf("no system bus (%s): no ROM to read\n", strerror(-r));
        return 0;
    }
    if (argc == 3 && !request_pick(bus, argv[2]))
        goto out;
    n = list_held(bus, &entries);
    if (n == 0)
        printf("no ROM held: nothing to read\n");
    for (i = 0; i < n; i++) {
        if (read_entry(bus, &entries[i]) != 0)
            status = 1;
    }
    read_covers(bus, entries, n);
    for (i = 0; i < n; i++)
        entry_free(&entries[i]);
    free(entries);
    if (n > 0 && status == 0)
        printf("done\n");
out:
    sd_bus_flush_close_unref(bus);
    return status;
}
