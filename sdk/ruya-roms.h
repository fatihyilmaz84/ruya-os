/* SPDX-License-Identifier: CC0-1.0 */
/*
 * The player's ROMs, for an emulator or a port on RuyaOS. Copy ruya-roms.{c,h} and ruya-bus.{c,h} into
 * your program, or link libruya. The guide is docs/developers/roms.md.
 *
 *     ruya_roms_ask *ask = NULL; ruya_rom *rom = NULL; const char *path = NULL;
 *     int r = argc > 1 ? ruya_roms_from_path(argv[1], &ask) : ruya_roms_started_or_pick("snes", &ask);
 *     while (r == 0) { draw_loading_screen(); r = ruya_roms_poll(ask); }           (once per frame)
 *     if (r > 0) r = ruya_roms_take(ask, &rom);
 *     ruya_roms_ask_free(ask);            (after -ENODEV keep it for "Try again", below)
 *     if (r == 0 && (r = ruya_roms_path(rom, &path)) == 0) { core_load(path); ... core_unload(); }
 *     if (r < 0) show_start_page(r);      (never ask again by yourself: wait for a button)
 *     ruya_roms_close(rom);               (NULL after an error, which is fine)
 *
 * examples/roms.c is this as a whole program.
 *
 * Waiting: only ruya_roms_wait waits for the console or the player. ruya_roms_from_path, _path, _read and
 * _close touch files and may wait for a disk. No other call waits.
 * Threads: any thread may call; use one ask, or one ROM, in one thread at a time. The library has one
 * thread of its own, from the first ask until your program ends; it takes no signals and never calls you.
 * After fork() without exec the child gets -ECHILD. A plugin that carries this library stays in memory after
 * its dlclose, because of that thread.
 * Returns: 0 or more, or a negative errno; then every output pointer is NULL. Free functions take NULL.
 *   -ENOSYS     not on RuyaOS (a PC, Windows), a RuyaOS without the ROM door, or your manifest lacks
 *               --system-talk-name=org.ruyaos.Platform1: offer your own way to open a file, and do not ask again
 *   -EPERM      the console does not see a sandboxed app of a signed-in player
 *   -ECANCELED  no ROM was given. NOT always a no of the player (a profile switch and a time-out look the
 *               same): never store it, never ask again in a loop
 *   -EACCES     you hold no permission for this now, or another player is signed in
 *   -ENOENT     there is no such ROM (any more)
 *   -ENODEV     its drive is not connected, or no longer has it: offer a button "Try again". Keep the ask;
 *               when the player presses it: ruya_roms_open(ruya_roms_ask_info(ask), &again), and then
 *               ruya_roms_ask_free(ask)
 *   -EBUSY      a question is open already, or the console stayed busy
 *   -EMFILE     your program has too many files open
 *   -EIO        the console or the disk failed
 *   -EINVAL, -ENOMEM
 * RUYA_DEBUG=1 in the environment prints each call to the console and its answer to stderr.
 *
 * Experimental: names may change; your app carries it, RuyaOS does not provide it.
 * SDK version: 0.1.0
 */
#ifndef RUYA_ROMS_H
#define RUYA_ROMS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define RUYA_ROMS_MAX_SHA1S 16
#define RUYA_ROMS_MAX_MEMBERS 128
typedef struct ruya_roms_ask ruya_roms_ask; /* a question on its way */
typedef struct ruya_rom ruya_rom;           /* one open ROM; a set (cue, gdi, m3u) is one ROM */

/* What the console knows of a ROM. Every text is NULL when not known; from a path only `members` and
 * `available` are set (1). */
typedef struct {
    const char *id;     /* the console's entry. Not the name of a save: it changes when it is imported again */
    const char *sha1;   /* 40 lowercase hex: the name of its saves (ruya_saves_open_rom) */
    const char *title;
    const char *system; /* "snes" */
    const char *region;
    uint32_t header;    /* bytes to skip in member 0 before the dump (a copier header), or 0 */
    uint32_t members;   /* files; member 0 is the one to open */
    uint32_t discs;
    int available;      /* 0: its drive was not there when this was read */
    int identified;     /* 0: the title is only the file's name */
} ruya_rom_info;

/* ---- Asking. 0 and an ask, which you always free. None waits for the console. A bad argument is -EINVAL
 * here; everything else is the ask's result. -EBUSY: one of your asks that can show a card has not ended, or
 * 16 asks have not. `system` is an id of the console's list ("snes"). */

/* The ROM the player started your app with. Shows nothing. -ENOENT after about 8 seconds: none. For a
 * program with its own start page: show the page at once and poll beside it. `system` may be NULL: any.
 * Call it once, at the start: ROMs that this process picked are never its answer. */
int ruya_roms_started(const char *system, ruya_roms_ask **out);
/* The same, and else the console's picker, without the 8 seconds when the console knows there was none. */
int ruya_roms_started_or_pick(const char *system, ruya_roms_ask **out);
/* The console's picker: the player chooses one ROM. For a button "Choose a game". In your app's first 8
 * seconds the answer can be the ROM it was started with, without a picker. */
int ruya_roms_pick(const char *system, ruya_roms_ask **out);
/* For a port: the player's copy of ONE game. `sha1s` are all its dumps you can use (1 to 16, the one you
 * like best first; capitals are fine), each without a copier header: the guide says which hash to list. Takes one
 * you hold already, else asks; of several copies one whose drive is connected goes first. Two games are two asks. */
int ruya_roms_hash(const char *system, const char *const *sha1s, size_t count, ruya_roms_ask **out);
/* The list of a system, or of everything (NULL). may_ask 0: -EACCES when the player never allowed it;
 * 1: asks them. Use 1 only after a press. Read it again whenever you show your list. */
int ruya_roms_list(const char *system, int may_ask, ruya_roms_ask **out);
/* Opens a ROM of a list you still have (`info` is copied). */
int ruya_roms_open(const ruya_rom_info *info, ruya_roms_ask **out);
/* A file by its path (UTF-8): ${rom} of a .play, or a file on a PC. Needs no console. Opens it now, so
 * the ask is over at once. The errors of open(); -EISDIR for a folder, -EINVAL for what is no file. */
int ruya_roms_from_path(const char *path, ruya_roms_ask **out);

/* ---- The answer. */
/* 1: it is there, take it. 0: not yet. Negative: it ended without one. Cheap: call it every frame. A
 * question to the player can take 10 minutes; opening ends within a minute, and so does a list, but for one
 * of tens of thousands of ROMs. Say "Loading", never "Answer the question": there may be none on the screen. */
int ruya_roms_poll(ruya_roms_ask *ask);
/* The same, but waits up to `ms` for it (-1: until it ends, at most about 11 minutes). Never in the thread
 * that draws. A signal does not end it: to stop on SIGTERM call it with 100 in a loop. */
int ruya_roms_wait(ruya_roms_ask *ask, int ms);
/* 0 and the ROM (yours: ruya_roms_close). -EAGAIN: not yet. -EINVAL: taken already, or it was a list. */
int ruya_roms_take(ruya_roms_ask *ask, ruya_rom **out);
/* 0 and the list, by system and title (yours: ruya_roms_list_free; it outlives the ask, which you free as ever).
 * Empty: NULL and 0. Errors as above. */
int ruya_roms_take_list(ruya_roms_ask *ask, ruya_rom_info **list, size_t *count);
void ruya_roms_list_free(ruya_rom_info *list, size_t count);
/* Which ROM it was about, after an error in opening it: for -ENODEV, to say its title (which can be NULL) and to offer
 * "Try again" with ruya_roms_open, only when the player presses it. Valid until the ask is freed. NULL when the ask ended before a ROM was chosen, or not with an error. */
const ruya_rom_info *ruya_roms_ask_info(ruya_roms_ask *ask);
/* Ends the ask, also in the middle: the console's card closes, and what was not taken is closed. */
void ruya_roms_ask_free(ruya_roms_ask *ask);

/* ---- An open ROM. It stays readable until you close it, also when the permission is taken back. */
const ruya_rom_info *ruya_roms_info(const ruya_rom *rom); /* valid until the close */
/* Its path under its real name, for a core that opens files; a set's other files are beside it. Valid until
 * the close and only in this process. Never realpath() it, never store it, write no save beside it. */
int ruya_roms_path(ruya_rom *rom, const char **path);
/* A member's file name, or NULL. */
const char *ruya_roms_member_name(const ruya_rom *rom, uint32_t member);
/* A member whole, from its first byte (see `header`), in a new buffer; free() it. -EFBIG when it is larger
 * than `max`: give the most your machine can use. */
int ruya_roms_read(ruya_rom *rom, uint32_t member, size_t max, void **data, size_t *len);
/* A member's read-only fd; it stays the library's: do not close it. Use pread(), never mmap() (a pulled
 * drive would be SIGBUS). For a core in a child process, clear FD_CLOEXEC. Windows: -ENOSYS. */
int ruya_roms_fd(const ruya_rom *rom, uint32_t member);
/* Closes its files and removes its folder. Close as soon as you are done: an open ROM blocks Eject. */
void ruya_roms_close(ruya_rom *rom);

#ifdef __cplusplus
}
#endif

#endif
