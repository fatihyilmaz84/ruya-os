/* SPDX-License-Identifier: CC0-1.0 */
/* ruya_rom_materialise_set(): see ruya-rom-set.h. Linux only (/proc/self/fd, renameat2). */
#define _GNU_SOURCE
#include "ruya-rom-set.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/random.h>
#include <sys/stat.h>
#include <unistd.h>

#define ENTRY_ID_LEN 32
#define ROMS_DIR "ruya-roms"

static int valid_entry_id(const char *id)
{
    size_t i;
    if (!id)
        return 0;
    for (i = 0; i < ENTRY_ID_LEN; i++) {
        char c = id[i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')))
            return 0;
    }
    return id[ENTRY_ID_LEN] == '\0';
}

/* A plain name: not empty, ".", ".." or with a '/', so the link lands in the folder itself. */
static int valid_member_name(const char *name)
{
    return name && *name && strcmp(name, ".") != 0 && strcmp(name, "..") != 0 &&
           !strchr(name, '/');
}

static int check_members(const struct ruya_rom_member *members, size_t n)
{
    size_t i, j;
    if (!members || n == 0 || n > RUYA_ROM_MAX_MEMBERS)
        return -EINVAL;
    for (i = 0; i < n; i++) {
        if (!valid_member_name(members[i].name))
            return -EINVAL;
        for (j = 0; j < i; j++)
            if (strcmp(members[i].name, members[j].name) == 0)
                return -EINVAL;
        if (members[i].fd < 0 || fcntl(members[i].fd, F_GETFD) < 0)
            return -EBADF;
    }
    return 0;
}

/* Removes the folder `name` below `dir` and the links in it; a leftover is no error (the new
 * folder is already in place). */
static void remove_folder(int dir, const char *name)
{
    int fd = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    DIR *d;
    struct dirent *e;
    if (fd < 0) {
        unlinkat(dir, name, 0); /* the old one was not a folder */
        return;
    }
    d = fdopendir(fd);
    if (!d) {
        close(fd);
        return;
    }
    while ((e = readdir(d)) != NULL)
        if (strcmp(e->d_name, ".") != 0 && strcmp(e->d_name, "..") != 0)
            unlinkat(fd, e->d_name, 0);
    closedir(d);
    unlinkat(dir, name, AT_REMOVEDIR);
}

/* A fresh, empty folder ".<entry-id>.<random>" below `dir` (0700); 0 and its name, or -errno. */
static int fresh_folder(int dir, const char *entry_id, char *name, size_t size)
{
    int tries;
    for (tries = 0; tries < 16; tries++) {
        unsigned int r;
        if (getrandom(&r, sizeof r, 0) != (ssize_t)sizeof r)
            return -errno;
        snprintf(name, size, ".%s.%08x", entry_id, r);
        if (mkdirat(dir, name, 0700) == 0)
            return 0;
        if (errno != EEXIST)
            return -errno;
    }
    return -EEXIST;
}

int ruya_rom_materialise_set(const char *entry_id, const struct ruya_rom_member *members, size_t n,
                             char *path, size_t path_size)
{
    const char *runtime = getenv("XDG_RUNTIME_DIR");
    char tmp[ENTRY_ID_LEN + 16];
    int rt = -1, base = -1, folder = -1, err;
    struct stat st;
    size_t i;
    int len;

    if (path && path_size > 0)
        path[0] = '\0';
    if (!path || !valid_entry_id(entry_id))
        return -EINVAL;
    err = check_members(members, n);
    if (err < 0)
        return err;
    if (!runtime || runtime[0] != '/')
        return -ENOENT;
    len = snprintf(path, path_size, "%s/%s/%s/%s", runtime, ROMS_DIR, entry_id, members[0].name);
    if (len < 0 || (size_t)len >= path_size) {
        if (path_size > 0)
            path[0] = '\0';
        return -ENAMETOOLONG;
    }
    path[0] = '\0'; /* until the folder is in place */

    rt = open(runtime, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (rt < 0)
        return -errno;
    if (mkdirat(rt, ROMS_DIR, 0700) < 0 && errno != EEXIST) {
        err = -errno;
        goto out;
    }
    base = openat(rt, ROMS_DIR, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (base < 0) {
        err = -errno;
        goto out;
    }
    /* Ours alone: a folder somebody else made, or one others may write to, is refused. */
    if (fstat(base, &st) < 0 || st.st_uid != geteuid() || (st.st_mode & 0077) != 0) {
        err = -EPERM;
        goto out;
    }

    err = fresh_folder(base, entry_id, tmp, sizeof tmp);
    if (err < 0)
        goto out;
    folder = openat(base, tmp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (folder < 0) {
        err = -errno;
        remove_folder(base, tmp);
        goto out;
    }
    for (i = 0; i < n; i++) {
        char target[32];
        snprintf(target, sizeof target, "/proc/self/fd/%d", members[i].fd);
        if (symlinkat(target, folder, members[i].name) < 0) {
            err = -errno;
            remove_folder(base, tmp);
            goto out;
        }
    }

    /* Into place: swapped with the folder of an earlier call, which then goes; or, with none, a
     * plain rename. */
    if (renameat2(base, tmp, base, entry_id, RENAME_EXCHANGE) == 0) {
        remove_folder(base, tmp);
    } else if (errno == ENOENT) {
        if (renameat(base, tmp, base, entry_id) < 0) {
            err = -errno;
            remove_folder(base, tmp);
            goto out;
        }
    } else {
        err = -errno;
        remove_folder(base, tmp);
        goto out;
    }
    snprintf(path, path_size, "%s/%s/%s/%s", runtime, ROMS_DIR, entry_id, members[0].name);
    err = 0;
out:
    if (folder >= 0)
        close(folder);
    if (base >= 0)
        close(base);
    close(rt);
    return err;
}
