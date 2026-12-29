/* SPDX-License-Identifier: CC0-1.0 */
/*
 * rom-reader: the smallest program that reads a ROM through the console's ROM door, with ruya-roms
 * (sdk/, experimental). It asks the player for one ROM of a system, or takes the one it was started with,
 * prints each file's name, size and SHA-1 and which of them has the record's, and then the path an emulator
 * core would open, with every other file of a set beside it under its real name. Last it shows the ROM's box
 * art, which the library leaves to a program's own bus code: Platform1.Roms.OpenRomArt.
 * Without a service, without a bus, or when the player gives nothing, it says so and exits 0.
 *
 * It talks to the system bus, as an app does on a console (through its one permission,
 * --system-talk-name=org.ruyaos.Platform1). Off the console, `make test` points the system bus at
 * a private bus with the developer mock on it (DBUS_SYSTEM_BUS_ADDRESS).
 *
 *     rom-reader --pick <system>   ask the player to pick one ROM of <system> (a systems.toml id)
 *     rom-reader [--held]          read the ROM the player started it with; no argument is what the
 *                                  console and the Flatpak manifest run
 *
 * Exit status: 0, also when there is no ROM to read; 1 when a file does not read, none is as the record says
 * or the folder is wrong; 2 for a wrong command line.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include <systemd/sd-bus.h>

#include "ruya-roms.h"
#include "sha1.h"

#define MAX_COVERS 32 /* the most entries one OpenRomArt takes */

/* Why there is no ROM. None of these is a fault of this program. */
static void say_none(int err)
{
    const char *why = strerror(-err);
    switch (err) {
    case -ENOSYS: why = "no Platform service, or no permission to talk to it"; break;
    case -ECANCELED: why = "none was given"; break; /* not always the player's no: never store it */
    case -ENOENT: why = "none was given to this program"; break;
    case -EACCES: why = "not allowed now"; break;
    case -ENODEV: why = "its drive is not connected, or no longer has it"; break;
    case -EBUSY: why = "the console is busy"; break;
    }
    printf("no ROM: %s\n", why);
}

/* The box art of up to MAX_COVERS entries in one call; prints each cover's size and SHA-1, read from its fd. The
 * fds belong to the reply: this reads them before it goes; duplicate one to keep it. A cover is optional (none
 * fetched yet, artwork off, offline), and an entry without one is left out of the reply, so no cover is never an
 * error here. A program with a list asks for the covers on its screen in one call, and keeps each picture under
 * the token that came with it. Left out here: after "busy" or "rate-limited" ask again after a pause. */
static void read_covers(const char *const *ids, size_t n)
{
    sd_bus *bus = NULL;
    sd_bus_message *call = NULL, *reply = NULL;
    sd_bus_error error = SD_BUS_ERROR_NULL;
    const char *status = NULL, *id, *token;
    int got = 0, fd, r;

    r = sd_bus_open_system(&bus);
    if (r >= 0)
        r = sd_bus_message_new_method_call(bus, &call, "org.ruyaos.Platform1", "/org/ruyaos/Platform1",
                                           "org.ruyaos.Platform1.Roms", "OpenRomArt");
    if (r >= 0)
        r = sd_bus_message_open_container(call, 'a', "s");
    for (size_t i = 0; r >= 0 && i < n && i < MAX_COVERS; i++)
        r = sd_bus_message_append(call, "s", ids[i]);
    if (r >= 0)
        r = sd_bus_message_close_container(call);
    if (r >= 0)
        r = sd_bus_call(bus, call, 0, &error, &reply);
    if (r >= 0)
        r = sd_bus_message_read(reply, "s", &status);
    if (r >= 0)
        r = sd_bus_message_enter_container(reply, 'a', "(ssh)");
    while (r >= 0 && (r = sd_bus_message_read(reply, "(ssh)", &id, &token, &fd)) > 0) {
        char hex[41];
        uint64_t size = 0;
        int err = sha1_fd(fd, 0, hex, &size);
        if (err != 0)
            printf("box art %s: cannot read (%s)\n", id, strerror(err));
        else
            printf("box art %s: %llu bytes, sha1 %s (token %s)\n", id, (unsigned long long)size, hex, token);
        got++;
    }
    if (r < 0)
        printf("OpenRomArt failed (%s)\n", error.message ? error.message : strerror(-r));
    else
        printf("OpenRomArt: %s, %d of %zu covers\n", status, got, n);
    sd_bus_error_free(&error);
    sd_bus_message_unref(call);
    sd_bus_message_unref(reply); /* closes its fds */
    sd_bus_flush_close_unref(bus);
}

/* Each file from its fd, against the record. 0, or 1 when something is wrong. */
static int read_members(const ruya_rom *rom)
{
    const ruya_rom_info *info = ruya_roms_info(rom);
    int bad = 0, found = 0;
    for (uint32_t i = 0; i < info->members; i++) {
        const char *name = ruya_roms_member_name(rom, i);
        char hex[41];
        uint64_t size = 0;
        /* The record's hash is of the dump: a single file's bytes after its header (a set has none). */
        int err = sha1_fd(ruya_roms_fd(rom, i), info->header, hex, &size);
        if (err != 0) {
            printf("member %s: cannot read (%s)\n", name, strerror(err));
            bad = 1;
            continue;
        }
        printf("member %s: %llu bytes, sha1 %s\n", name, (unsigned long long)size, hex);
        if (!found && info->sha1 && strcmp(info->sha1, hex) == 0) {
            printf("the record's sha1 is %s's\n", name);
            found = 1;
        }
    }
    if (!found) {
        printf("no file has the record's sha1\n");
        bad = 1;
    }
    return bad;
}

/* What an emulator core opens: the first file, by path. A cue, gdi or m3u names the others, and a core looks for
 * them beside the path it was given: each must be there under its name. */
static int read_folder(const ruya_rom *rom, const char *path)
{
    const int folder = (int)(strrchr(path, '/') - path);
    int bad = 0;
    printf("open this: %s\n", path);
    for (uint32_t i = 0; i < ruya_roms_info(rom)->members; i++) {
        const char *name = ruya_roms_member_name(rom, i);
        char by_name[8192], hex[41], want[41];
        uint64_t size = 0;
        int fd, same;
        snprintf(by_name, sizeof by_name, "%.*s/%s", folder, path, name);
        fd = open(by_name, O_RDONLY | O_CLOEXEC);
        same = fd >= 0 && sha1_fd(fd, 0, hex, &size) == 0 && sha1_fd(ruya_roms_fd(rom, i), 0, want, &size) == 0 &&
               strcmp(hex, want) == 0;
        printf("through the folder: %s %s as its fd\n", name, same ? "reads" : "does not read");
        bad |= !same;
        if (fd >= 0)
            close(fd);
    }
    return bad;
}

static int read_rom(ruya_rom *rom)
{
    const ruya_rom_info *info = ruya_roms_info(rom);
    const char *path = NULL;
    char id[33], was[8192];
    int bad, r;

    printf("entry %s: %s (%s), %u members\n", info->id, info->title ? info->title : "?",
           info->system ? info->system : "?", (unsigned)info->members);
    if (info->header)
        printf("the dump starts after a header of %u bytes\n", (unsigned)info->header);
    bad = read_members(rom);
    r = ruya_roms_path(rom, &path);
    if (r < 0) {
        printf("cannot make the folder: %s\n", strerror(-r));
        bad = 1;
    } else {
        bad |= read_folder(rom, path);
    }
    snprintf(id, sizeof id, "%s", info->id);
    snprintf(was, sizeof was, "%s", r < 0 ? "" : path);

    /* A game keeps the ROM open while it plays; this sample is done with it. After the close nothing of it is
     * valid any more, info and path included. */
    ruya_roms_close(rom);
    if (was[0] && access(was, F_OK) != 0)
        printf("closed: the folder is removed\n");
    else if (was[0])
        printf("closed, but the folder is still there\n"), bad = 1;

    read_covers((const char *const[]){id}, 1);
    return bad;
}

int main(int argc, char **argv)
{
    ruya_roms_ask *ask = NULL;
    ruya_rom *rom = NULL;
    int r, bad;

    setvbuf(stdout, NULL, _IOLBF, 0);
    if (!(argc == 1 || (argc == 2 && strcmp(argv[1], "--held") == 0) ||
          (argc == 3 && strcmp(argv[1], "--pick") == 0))) {
        fprintf(stderr, "usage: rom-reader [--held] | --pick <system>\n");
        return 2;
    }
    if (argc == 3) {
        printf("asking for a ROM of %s\n", argv[2]);
        r = ruya_roms_pick(argv[2], &ask);
    } else {
        r = ruya_roms_started(NULL, &ask);
    }
    if (r == 0)
        r = ruya_roms_wait(ask, -1); /* a program with a window polls once per frame instead */
    if (r > 0)
        r = ruya_roms_take(ask, &rom);
    ruya_roms_ask_free(ask);
    if (r < 0) {
        say_none(r);
        return 0;
    }
    bad = read_rom(rom);
    if (!bad)
        printf("done\n");
    return bad;
}
