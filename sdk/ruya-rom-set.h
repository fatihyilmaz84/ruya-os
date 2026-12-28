/* SPDX-License-Identifier: CC0-1.0 */
/*
 * ruya-rom-set: turn the read-only fds that org.ruyaos.Platform1.Roms.OpenRom hands an app into a
 * folder an emulator core can open by path (ADR-048 A11 point 7). Copy these two files into your
 * app, or link libruya (README.md, beside this file); they need only libc.
 *
 * What it does, and nothing more: it makes $XDG_RUNTIME_DIR/ruya-roms/<entry-id>/ (0700) holding
 * one symbolic link per member, named exactly as the member, to /proc/self/fd/<fd>, and gives you
 * the path of the FIRST member's link. OpenRom lists a set's descriptor (m3u, cue or gdi) first,
 * then the files it names; a single file is its only member: the first member is always the one to
 * open. It never reads or parses a descriptor, so it works the same for every format. When you are
 * done with the set, ruya_rom_release_set() closes the fds and removes the folder.
 *
 * Rules your app keeps:
 *   - Open the path it gives you as it is. Never canonicalise it (realpath, readlink -f): the
 *     members are not side by side anywhere else, so a cue's FILE lines resolve only in this folder.
 *   - /proc/self is the opener's. A child process that opens the set (a core in its own process)
 *     must inherit the fds: clear FD_CLOEXEC on each, and give it the same numbers.
 *   - Keep the fds open while the set is in use. They stay valid until you close them, also when
 *     the player takes the permission back; after that the links point nowhere.
 *   - The folder belongs to the entry id, not to one set: release the earlier set before you make
 *     the same entry again (a game loaded anew). Else the folder holds the newer set's links, and
 *     releasing the earlier one afterwards removes them: the newer path stops resolving.
 *   - The helper only ever removes its own links (links to /proc/self/fd/<n>). A file your app or
 *     a core wrote into the folder is never deleted, but it is no safe place for one: the next
 *     materialise moves the whole old folder aside, to
 *     $XDG_RUNTIME_DIR/ruya-roms/.<entry-id>.<random>. The helper never removes a folder moved
 *     aside: it stays until your app removes it, or the runtime folder itself goes (in a sandbox,
 *     with your instance). Keep saves in $XDG_DATA_HOME.
 *   - A member is a plain name. A descriptor that names a file in a sub-folder ("sub/x.bin") or an
 *     absolute path cannot resolve here.
 *   - Opening a link opens the member's file again (a new open, not your fd): it works because the
 *     console's collection keeps its files readable (mode 0644).
 *
 * Experimental: names may change; your app carries it, RuyaOS does not provide it.
 * SDK version: 0.1.0
 */
#ifndef RUYA_ROM_SET_H
#define RUYA_ROM_SET_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The most members an entry has (ADR-048 A10 point 3): a 99-track disc and its cue fit. */
#define RUYA_ROM_MAX_MEMBERS 128

/* One member as OpenRom gives it: its file name and its read-only fd (yours: keep it open). */
struct ruya_rom_member {
    const char *name;
    int fd;
};

/*
 * Makes the folder for the entry `entry_id` (32 lowercase hex, as ListRoms and OpenRom give it)
 * from `n` members in OpenRom's order, and writes the path of the first member's link into
 * `path` (`path_size` bytes). Each call builds the folder afresh: a new folder is filled, then
 * put in place of the old one, so no link of an earlier call survives (an old folder that holds
 * more than the helper's links stays, under its new name).
 *
 * Returns 0, or a negative errno: -EINVAL for an entry id that is not 32 lowercase hex, no member
 * or more than RUYA_ROM_MAX_MEMBERS, or a member name that is empty, ".", "..", has a '/' or is
 * there twice; -EBADF for a member fd that is not open; -ENOENT when XDG_RUNTIME_DIR is not set;
 * -ENAMETOOLONG when the path does not fit `path`; any other error of mkdir, symlink or rename.
 * -ENOTDIR or -EPERM when ruya-roms is not a 0700 folder of yours.
 * On an error `path` is the empty string and the folder of an earlier call is left as it was.
 */
int ruya_rom_materialise_set(const char *entry_id, const struct ruya_rom_member *members, size_t n,
                             char *path, size_t path_size);

/*
 * The end of a set (call it before you make the same entry again): closes every member's fd that is not -1 and sets it to -1, then removes the
 * helper's links in $XDG_RUNTIME_DIR/ruya-roms/<entry-id>/ and the folder itself. Call it when
 * nothing opens the set any more (the core has closed the game; a child process that got the fds
 * has ended). Calling it for a set that has no folder, or twice, is fine.
 *
 * The fds are closed whatever it returns. Returns 0, or a negative errno: -EINVAL for an entry id
 * that is not 32 lowercase hex; -ENOENT when XDG_RUNTIME_DIR is not set; -ENOTEMPTY when the folder
 * holds something the helper did not make (that stays, and the folder with it); -ENOTDIR when
 * ruya-roms or the entry's folder is not a folder (a link is never followed); -EPERM when ruya-roms
 * is not a 0700 folder of yours; any other error of open, unlink or rmdir (the first one, such as
 * -EACCES for a folder you may not write to).
 */
int ruya_rom_release_set(const char *entry_id, struct ruya_rom_member *members, size_t n);

#ifdef __cplusplus
}
#endif

#endif
