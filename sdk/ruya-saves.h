/* SPDX-License-Identifier: CC0-1.0 */
/*
 * Save games and save states for a game on RuyaOS. Copy this file and ruya-saves.c
 * into your game; they need a C11 compiler and Linux, nothing else, and work the same off the
 * console. The guide is docs/developers/saves-and-data.md.
 *
 * A save is a folder below $XDG_DATA_HOME (saves/<game>/<slot> or states/<game>/<slot>) that holds
 * your bytes and a slot.json which describes them. A write is whole or not at all, also when the
 * power goes: the old save stays until the new one is on the disk.
 *
 * Every function that can fail returns a negative errno value (-ENOSPC, ...) and then leaves every
 * pointer it was to fill NULL. -ENOMEM also means that no file handle is left. A ruya_saves never
 * changes after ruya_saves_open, so any thread may use it; a write waits for the disk (tens of
 * milliseconds), so make it from a worker thread.
 *
 * Experimental: names may change; your app carries it, RuyaOS does not provide it.
 * SDK version: 0.1.0
 */
#ifndef RUYA_SAVES_H
#define RUYA_SAVES_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The largest save and state, the largest picture, and how many slots a game has of each kind. */
#define RUYA_SAVE_MAX_BYTES ((size_t)256 << 20)
#define RUYA_STATE_MAX_BYTES ((size_t)1024 << 20)
#define RUYA_PICTURE_MAX_BYTES ((size_t)1 << 20)
#define RUYA_PICTURE_MAX_WIDTH 1280
#define RUYA_PICTURE_MAX_HEIGHT 720
#define RUYA_SAVES_MAX_SLOTS 100

typedef struct ruya_saves ruya_saves;

typedef enum {
    RUYA_SAVE = 0, /* progress, in your own format: every later version of your game reads it */
    RUYA_STATE = 1 /* a memory image: only a build that names its `compat` id can load it */
} ruya_save_kind;

/* All of it is copied. */
typedef struct {
    /* The `compat` ids this build can load, a NULL after the last. Without them no state fits. */
    const char *const *accepts;
    /* The name of this game, when your app holds several. */
    const char *game_title;
} ruya_saves_options;

/* What a slot says about itself. Only `slot` (and `compat` in a state) is required; a text you
 * leave out is NULL. */
typedef struct {
    ruya_save_kind kind;
    const char *slot;      /* the folder's name: [a-z0-9][a-z0-9._-]{0,31} */
    const char *title;     /* one plain line, at most 80 characters: "Harbour gate" */
    const char *progress;  /* the same, at most 120: "Chapter 3" */
    uint64_t play_seconds; /* played so far */
    int autosave;          /* 1 when the game saved by itself */
    const char *compat;    /* [A-Za-z0-9._+-]{1,64}: "examplecore-4.1" */
    const char *format_id; /* a save only: "sram" for a cartridge's raw battery memory */
    const void *picture;   /* a PNG of the moment; 640 x 360 is enough */
    size_t picture_len;
} ruya_save_info;

/* One slot of ruya_saves_list. */
typedef struct {
    ruya_save_info info; /* `picture` is NULL here: see picture_path */
    uint64_t saved_at;   /* seconds since 1970, by the console's clock */
    uint64_t size;       /* the bytes ruya_saves_read gives */
    char *picture_path;  /* the PNG's path until the slot is written again, or NULL */
    int fits;            /* 1: this build can load it; 0: "Made by another version" */
    int damaged;         /* 1: its slot.json cannot be read (only `info.slot` is set, `fits` is 0) */
    /* `fits` and `damaged` both 0 and `info.compat` NULL: a newer version of the format made it. Only
     * `info.slot` is set, and ruya_saves_write refuses that slot. */
} ruya_save_item;

/* Opens the saves of one game. `game` is NULL when your app is one game, else your own id for it,
 * [a-z0-9][a-z0-9._-]{0,63}. `options` may be NULL. Clears what a write that was cut left behind.
 * -EINVAL, -ENOENT (there is no data folder, so no save either), -ENOMEM, -EIO. After the last two the
 * saves may be there and you did not see them: as after a failed read, ask before you write. */
int ruya_saves_open(const char *game, const ruya_saves_options *options, ruya_saves **out);

/* The same for a ROM: `sha1` is its record's hashes.sha1 (40 lowercase hex digits; never its entry
 * id, never a hash you make), `system` its system id, `title` its name, or NULL. */
int ruya_saves_open_rom(const char *sha1, const char *system, const char *title,
                        const ruya_saves_options *options, ruya_saves **out);

/* Writes a slot. 0: it is on the disk. 1: it is, without its picture, which is no PNG or too big.
 * Negative: tell the player. The slot holds what it held; only after -EIO it may hold the new save
 * instead, whole as well.
 * -EINVAL (a state without `compat`, a name or text the rules refuse), -EFBIG (over a limit
 * above), -ENOSPC (the disk is full), -EBUSY (another writer has the slot), -ENOTSUP (the slot was
 * made by a newer version of the format), -EIO, -ENOMEM.
 * It does write over a slot whose `compat` you cannot load, and over a damaged one: see the next. */
int ruya_saves_write(ruya_saves *s, const ruya_save_info *info, const void *data, size_t len);

/* Reads a slot into a new buffer; free() it. 0, or 1 when the last save was damaged and this is
 * the one before it. -EINVAL, -ENOENT (no such slot), -EBADMSG (nothing whole in it), -ENOTSUP
 * (made by another version: `compat` or the format does not fit), -EIO, -ENOMEM.
 * Start a new game by itself only after -ENOENT. After any other error, or when you cannot parse the
 * bytes, ask the player before you write this slot: two writes replace all that is in it. */
int ruya_saves_read(ruya_saves *s, ruya_save_kind kind, const char *slot, void **data, size_t *len);

/* The game's slots, the newest first, without reading their data. No slot: 0 and a NULL list.
 * -EINVAL, -EIO, -ENOMEM. */
int ruya_saves_list(ruya_saves *s, ruya_save_kind kind, ruya_save_item **list, size_t *count);
void ruya_saves_list_free(ruya_save_item *list, size_t count);

/* Deletes a slot. The older versions the console keeps stay, but it makes one only after a run of
 * your game: for a save made since the game started this is final. So ask the player first, with
 * Cancel focused. -EINVAL, -ENOENT, -EBUSY, -EIO. */
int ruya_saves_remove(ruya_saves *s, ruya_save_kind kind, const char *slot);

/* Only after the last call on `s` has returned, in every thread. */
void ruya_saves_close(ruya_saves *s);

#ifdef __cplusplus
}
#endif

#endif
