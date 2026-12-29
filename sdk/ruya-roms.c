/* SPDX-License-Identifier: CC0-1.0 */
/* ruya-roms: see ruya-roms.h. The console's door, the folder and their thread are Linux only; the ROM from a
 * path works everywhere. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "ruya-roms.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#ifdef _WIN32
#include <io.h>
#include <windows.h>
#else
#include <unistd.h>
#endif

#ifdef __linux__
#include <dirent.h>
#include <limits.h>
#include <stdatomic.h>
#include <sys/random.h>

#include "ruya-bus.h"
#endif

#define ENTRY_ID_LEN 32
#define SHA1_LEN 40
#define SYSTEM_ID_MAX 32

/* One file of a ROM: its plain name and its fd (ours). */
struct member {
    const char *name;
    int fd;
};

struct ruya_rom {
    ruya_rom_info info;
    char *path;     /* what ruya_roms_path gives, once it is known */
    char *folder;   /* the name of our folder, when we made one */
    int folder_pid; /* the process that made it: a child of fork() leaves it alone */
    uint32_t count;
    struct member members[];
};

enum kind { STARTED, STARTED_OR_PICK, PICK, HASH, LIST, OPEN, FROM_PATH };

struct ruya_roms_ask {
    enum kind kind;
    char system[SYSTEM_ID_MAX + 1]; /* "": any */
    char (*sha1s)[SHA1_LEN + 1];
    size_t sha1_count;
    int may_ask;
    int local; /* it was over when it began: no thread knows it, and no lock is needed */
    /* What the game sees, under the lock. */
    int result; /* 0 while it runs, 1, or a negative errno */
    int freed, taken;
    ruya_rom *rom;
    ruya_rom_info *list;
    size_t list_count;
#ifdef __linux__
    int pid;
    ruya_bus_step begin, end;
    /* The thread's own, from here on. */
    /* ASKED: the question is open and has a name. REQUESTING: it may be open. */
    enum { WORKING, WAITING_HELD, REQUESTING, ASKED, OVER } step;
    int ending;        /* the game freed it */
    int restarts;      /* how often the service left in the middle */
    int begun;         /* the console answered something since ask_begin */
    int last_look;     /* the 8 seconds are over */
    int held_changed;  /* HeldChanged came while the list was on its way */
    int launched;      /* HeldChanged came while the question was open */
    int player_asked;  /* a list: the player allowed it, so another no is the end */
    char request[ENTRY_ID_LEN + 1];
    char withdrawn[ENTRY_ID_LEN + 1]; /* the question that `cancel` names */
    const char *scope; /* of the list on its way */
    uint32_t offset;
    char (*given)[ENTRY_ID_LEN + 1]; /* the ids the player's answer brought */
    size_t given_count;
    ruya_rom_info found; /* the record to open */
    ruya_rom_info *page;
    size_t page_count, page_room;
    ruya_bus_call call, side, cancel;
    ruya_bus_timer timer, limit;
    struct ruya_roms_ask *next;
#endif
};

/* ---- Records. */

static char *copy(const char *text)
{
    size_t size = text ? strlen(text) + 1 : 0;
    char *out = size ? malloc(size) : NULL;
    return out ? memcpy(out, text, size) : NULL;
}

static void info_clear(ruya_rom_info *info)
{
    free((char *)info->id);
    free((char *)info->sha1);
    free((char *)info->title);
    free((char *)info->system);
    free((char *)info->region);
    memset(info, 0, sizeof *info);
}

/* `text` starts with `len` lowercase hex digits. */
static int hex(const char *text, size_t len)
{
    for (size_t i = 0; i < len; i++)
        if (!((text[i] >= '0' && text[i] <= '9') || (text[i] >= 'a' && text[i] <= 'f')))
            return 0;
    return 1;
}

static int is_hex(const char *text, size_t len)
{
    return text && hex(text, len) && text[len] == '\0';
}

/* The rule of the console's list (services/ruya-ids): [a-z0-9_], 1 to 32, and no word the door uses itself. */
static int valid_system(const char *id)
{
    size_t len = id ? strspn(id, "abcdefghijklmnopqrstuvwxyz0123456789_") : 0;
    return len > 0 && len <= SYSTEM_ID_MAX && id[len] == '\0' && strcmp(id, "all") != 0 && strcmp(id, "held") != 0 &&
           strcmp(id, "manage") != 0;
}

/* ---- Files. */

static void close_fd(int fd)
{
#ifdef _WIN32
    _close(fd);
#else
    close(fd);
#endif
}

/* A read-only fd of the file, or a negative errno. */
static int open_file(const char *path)
{
#ifdef _WIN32
    struct _stat64 st;
    int fd, len = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
    wchar_t *wide = len > 0 ? malloc((size_t)len * sizeof *wide) : NULL;
    DWORD kind;
    if (!wide)
        return len > 0 ? -ENOMEM : -EINVAL;
    MultiByteToWideChar(CP_UTF8, 0, path, -1, wide, len);
    kind = GetFileAttributesW(wide);
    fd = kind != INVALID_FILE_ATTRIBUTES && (kind & FILE_ATTRIBUTE_DIRECTORY) ? -EISDIR
                                                                              : _wopen(wide, _O_RDONLY | _O_BINARY | _O_NOINHERIT);
    if (fd == -1)
        fd = -errno;
    free(wide);
    if (fd >= 0 && (_fstat64(fd, &st) != 0 || (st.st_mode & _S_IFMT) != _S_IFREG)) {
        close_fd(fd);
        return -EINVAL;
    }
    return fd;
#else
    struct stat st;
    int err, fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK); /* never waits for the other end of a pipe */
    if (fd < 0)
        return -errno;
    err = fstat(fd, &st) < 0 ? -errno : S_ISDIR(st.st_mode) ? -EISDIR : S_ISREG(st.st_mode) ? 0 : -EINVAL;
    if (err) {
        close(fd);
        return err;
    }
    return fd;
#endif
}

/* The size of the open file, or a negative errno. */
static int64_t file_size(int fd)
{
#ifdef _WIN32
    return _filelengthi64(fd) < 0 ? -errno : _filelengthi64(fd);
#else
    struct stat st;
    return fstat(fd, &st) < 0 ? -errno : (int64_t)st.st_size;
#endif
}

/* Up to `size` bytes from `offset` on: how many, 0 at the end, or a negative errno. */
static int64_t read_at(int fd, char *buffer, size_t size, int64_t offset)
{
    int64_t got;
    if (size > (1u << 30))
        size = 1u << 30;
#ifdef _WIN32
    got = _lseeki64(fd, offset, SEEK_SET) < 0 ? -1 : _read(fd, buffer, (unsigned)size);
#else
    do
        got = pread(fd, buffer, size, (off_t)offset);
    while (got < 0 && errno == EINTR);
#endif
    return got < 0 ? -errno : got;
}

/* A ROM with room for `count` files and none in it yet, or NULL. */
static ruya_rom *rom_new(uint32_t count)
{
    ruya_rom *rom = calloc(1, sizeof *rom + count * sizeof rom->members[0]);
    for (uint32_t i = 0; rom && i < count; i++)
        rom->members[i].fd = -1;
    if (rom)
        rom->count = count;
    return rom;
}

#ifdef __linux__
/* ---- The folder: a set's files side by side under their real names, from fds alone (ADR-048 A11 point 7). A core
 * opens the first by its path and finds the others beside it. It never reads a descriptor (cue, gdi, m3u). */

#define ROMS_DIR "ruya-roms"
/* Every link we make points here, with the fd's number after it. */
#define FD_DIR "/proc/self/fd/"

/* The name of a folder of ours, "<entry id>.<pid>.<n>", and a NUL. */
#define FOLDER_NAME (ENTRY_ID_LEN + 1 + 11 + 1 + 10 + 1)

/* An entry id, and nothing after it that leaves the folder. */
static int valid_folder_name(const char *name)
{
    const char *rest = name + ENTRY_ID_LEN;
    return hex(name, ENTRY_ID_LEN) && (!*rest || *rest == '.') && strlen(name) < FOLDER_NAME &&
           rest[strspn(rest, ".0123456789")] == '\0';
}

/* A plain name: not empty, ".", ".." or with a '/', so the link lands in the folder itself. */
static int valid_member_name(const char *name)
{
    return name && *name && strcmp(name, ".") != 0 && strcmp(name, "..") != 0 &&
           !strchr(name, '/');
}

static int check_members(const struct member *members, size_t n)
{
    size_t i, j;
    if (!members || n == 0 || n > RUYA_ROMS_MAX_MEMBERS)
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

/* 1 when `name` in `folder` is a link as we make them. It reads the link, never follows
 * it. */
static int our_link(int folder, const char *name)
{
    char target[32];
    ssize_t len = readlinkat(folder, name, target, sizeof target);
    size_t i = sizeof FD_DIR - 1;
    if (len <= (ssize_t)i || (size_t)len >= sizeof target || memcmp(target, FD_DIR, i) != 0)
        return 0;
    for (; i < (size_t)len; i++)
        if (target[i] < '0' || target[i] > '9')
            return 0;
    return 1;
}

/* Removes our links in the folder `name` below `dir`, then the folder. Whatever else is
 * in it stays, and the folder with it (-ENOTEMPTY). A `name` that is no folder (a link to one
 * too) is left as it is (-ENOTDIR). 0, also when there is no `name`; else the -errno of what
 * failed first. */
static int remove_folder(int dir, const char *name)
{
    int fd = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    DIR *d;
    struct dirent *e;
    int err = 0;
    if (fd < 0)
        return errno == ENOENT ? 0 : -errno;
    d = fdopendir(fd);
    if (!d) {
        err = -errno;
        close(fd);
        return err;
    }
    while ((e = readdir(d)) != NULL)
        if (our_link(fd, e->d_name) && unlinkat(fd, e->d_name, 0) < 0 && errno != ENOENT && !err)
            err = -errno;
    closedir(d);
    if (unlinkat(dir, name, AT_REMOVEDIR) < 0 && errno != ENOENT && !err)
        err = -errno;
    return err;
}

/* Opens <runtime>/ruya-roms, making it first with `create`. The fd, or -errno: -ENOENT when it is
 * not there, -ENOTDIR when it is no folder, -EPERM when it is not ours alone. */
static int open_base(const char *runtime, int create)
{
    struct stat st;
    int rt, base, err = 0;

    rt = open(runtime, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (rt < 0)
        return -errno;
    if (create && mkdirat(rt, ROMS_DIR, 0700) < 0 && errno != EEXIST) {
        err = -errno;
        close(rt);
        return err;
    }
    base = openat(rt, ROMS_DIR, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (base < 0)
        err = -errno;
    close(rt);
    if (base < 0)
        return err;
    /* Ours alone: a folder somebody else made, or one others may write to, is refused. */
    if (fstat(base, &st) < 0 || st.st_uid != geteuid() || (st.st_mode & 0077) != 0) {
        close(base);
        return -EPERM;
    }
    return base;
}

/* A fresh, empty folder ".<of>.<random>" below `dir` (0700); 0 and its name, or -errno. */
static int fresh_folder(int dir, const char *of, char *name, size_t size)
{
    int tries;
    for (tries = 0; tries < 16; tries++) {
        unsigned int r;
        if (getrandom(&r, sizeof r, 0) != (ssize_t)sizeof r)
            return -errno;
        snprintf(name, size, ".%s.%08x", of, r);
        if (mkdirat(dir, name, 0700) == 0)
            return 0;
        if (errno != EEXIST)
            return -errno;
    }
    return -EEXIST;
}

/* Makes the folder `name` below $XDG_RUNTIME_DIR/ruya-roms (0700): one link per member, named as the member, to
 * /proc/self/fd/<fd>; and writes the path of the first member's link into `path`. A folder of that name (of a
 * process that died) is replaced whole: its links go, and what else is in it stays, moved aside to
 * .<name>.<random>. 0, or a negative errno, and then nothing has changed. */
static int folder_make(const char *name, const struct member *members, size_t n, char *path, size_t path_size)
{
    const char *runtime = getenv("XDG_RUNTIME_DIR");
    char tmp[FOLDER_NAME + 16];
    int base, folder = -1, err;
    size_t i;
    int len;

    if (path && path_size > 0)
        path[0] = '\0';
    if (!path || !valid_folder_name(name))
        return -EINVAL;
    err = check_members(members, n);
    if (err < 0)
        return err;
    if (!runtime || runtime[0] != '/')
        return -ENOENT;
    len = snprintf(path, path_size, "%s/%s/%s/%s", runtime, ROMS_DIR, name, members[0].name);
    if (len < 0 || (size_t)len >= path_size) {
        if (path_size > 0)
            path[0] = '\0';
        return -ENAMETOOLONG;
    }
    path[0] = '\0'; /* until the folder is in place */

    base = open_base(runtime, 1);
    if (base < 0)
        return base;

    err = fresh_folder(base, name, tmp, sizeof tmp);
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
        snprintf(target, sizeof target, FD_DIR "%d", members[i].fd);
        if (symlinkat(target, folder, members[i].name) < 0) {
            err = -errno;
            remove_folder(base, tmp);
            goto out;
        }
    }

    /* Into place: swapped with the folder of an earlier call, which then goes; or, with none, a
     * plain rename. */
    if (renameat2(base, tmp, base, name, RENAME_EXCHANGE) == 0) {
        remove_folder(base, tmp);
    } else if (errno == ENOENT) {
        if (renameat(base, tmp, base, name) < 0) {
            err = -errno;
            remove_folder(base, tmp);
            goto out;
        }
    } else {
        err = -errno;
        remove_folder(base, tmp);
        goto out;
    }
    snprintf(path, path_size, "%s/%s/%s/%s", runtime, ROMS_DIR, name, members[0].name);
    err = 0;
out:
    if (folder >= 0)
        close(folder);
    close(base);
    return err;
}

/* Closes every fd that is not -1, then removes our links and the folder. The fds are closed whatever it
 * returns: 0, or a negative errno, -ENOTEMPTY when the folder holds something that is not ours (that stays). */
static int folder_release(const char *name, struct member *members, size_t n)
{
    const char *runtime = getenv("XDG_RUNTIME_DIR");
    int base, err;
    size_t i;

    /* The fds first, whatever becomes of the folder. */
    for (i = 0; members && i < n; i++) {
        if (members[i].fd >= 0) {
            close(members[i].fd);
            members[i].fd = -1;
        }
    }
    if (!valid_folder_name(name))
        return -EINVAL;
    if (!runtime || runtime[0] != '/')
        return -ENOENT;
    base = open_base(runtime, 0);
    if (base < 0)
        return base == -ENOENT ? 0 : base;
    err = remove_folder(base, name);
    close(base);
    return err;
}

/* ---- The door. Everything below runs on the library's thread, but for start_ask. What the door answers is checked
 * here before anything uses it: ids, names, counts and what each fd is. */

#define PAGE 500          /* records in one ListRoms, the door's most */
#define MAX_PAGES 200     /* a list never ends when the door never comes to a last page */
#define MAX_GIVEN 256     /* the door's most ROMs in one answer */
#define MAX_TEXT 1024     /* a longer title is none */
#define LAUNCH_MS 8000    /* the door knows after 8 s with which ROM it started an app */
#define ANSWER_MS 660000  /* the door ends a question after 600 s */
#define WORK_MS 60000     /* everything between two such waits */
#define MAX_RESTARTS 2
#define MAX_ASKS 16

/* Under the lock: the asks that have not ended, and those of them that can show a card. */
static int running, running_cards;

static ruya_roms_ask *asks;
/* The ROMs that this process got from a question: never what it was started with. */
static char (*picked)[ENTRY_ID_LEN + 1];
static size_t picked_count;

static void ask_begin(ruya_roms_ask *ask);
static void ask_open(ruya_roms_ask *ask);
static void ask_list(ruya_roms_ask *ask, const char *scope, uint32_t offset);

static int shows_card(const ruya_roms_ask *ask)
{
    return ask->kind == STARTED_OR_PICK || ask->kind == PICK || ask->kind == HASH || (ask->kind == LIST && ask->may_ask);
}

static void clear_page(ruya_roms_ask *ask)
{
    ruya_roms_list_free(ask->page, ask->page_count);
    ask->page = NULL;
    ask->page_count = ask->page_room = 0;
}

/* The end of an ask the game has freed, once nothing of it is on its way. */
static void reap(ruya_roms_ask *ask)
{
    ruya_roms_ask **at = &asks;
    if (!ask->ending || ask->step == REQUESTING || ruya_bus_busy(&ask->cancel))
        return;
    while (*at && *at != ask)
        at = &(*at)->next;
    if (*at)
        *at = ask->next;
    ruya_bus_drop(&ask->call);
    ruya_bus_drop(&ask->side);
    ruya_bus_never(&ask->timer);
    ruya_bus_never(&ask->limit);
    clear_page(ask);
    info_clear(&ask->found);
    free(ask->given);
    free(ask->sha1s);
    free(ask);
}

/* 0, or -ENOMEM with nothing in `to`. */
static int info_copy(ruya_rom_info *to, const ruya_rom_info *from)
{
    *to = *from;
    to->id = copy(from->id);
    to->sha1 = copy(from->sha1);
    to->title = copy(from->title);
    to->system = copy(from->system);
    to->region = copy(from->region);
    if ((from->id && !to->id) || (from->sha1 && !to->sha1) || (from->title && !to->title) ||
        (from->system && !to->system) || (from->region && !to->region)) {
        info_clear(to);
        return -ENOMEM;
    }
    return 0;
}

/* ---- Withdrawing a question: the console closes its card. */

static int fill_cancel(sd_bus_message *m, void *arg)
{
    return ruya_sd.message_append(m, "s", ((ruya_roms_ask *)arg)->withdrawn);
}

static void on_cancelled(void *arg, int err, sd_bus_message *m)
{
    (void)err, (void)m; /* not-allowed: it had ended already */
    reap(arg);
}

static void withdraw(ruya_roms_ask *ask)
{
    ruya_bus_drop(&ask->cancel); /* of a question before this one, which is over since this one was opened */
    memcpy(ask->withdrawn, ask->request, sizeof ask->withdrawn);
    ask->cancel = (ruya_bus_call){.interface = "org.ruyaos.Platform1.Roms", .member = "CancelRomAccess",
                                  .fill = fill_cancel, .answered = on_cancelled, .arg = ask};
    ruya_bus_ask(&ask->cancel);
}

/* Tells the game: 1 with the rom or the list, or a negative errno. */
static void finish(ruya_roms_ask *ask, int result, ruya_rom *rom)
{
    ruya_rom_info *list = NULL;
    size_t count = 0;
    if (ask->step == ASKED)
        withdraw(ask);
    ask->step = OVER;
    ruya_bus_drop(&ask->call);
    ruya_bus_drop(&ask->side);
    ruya_bus_never(&ask->timer);
    ruya_bus_never(&ask->limit);
    if (result == 1 && ask->kind == LIST) {
        list = ask->page;
        count = ask->page_count;
        ask->page = NULL;
        ask->page_count = ask->page_room = 0;
    }
    ruya_bus_lock();
    if (!ask->freed) {
        ask->result = result;
        ask->rom = rom;
        ask->list = list;
        ask->list_count = count;
        rom = NULL;
        list = NULL;
        running--;
        running_cards -= shows_card(ask);
        ruya_bus_changed();
    }
    ruya_bus_unlock();
    ruya_roms_close(rom); /* it was freed at this very moment */
    ruya_roms_list_free(list, count);
}

static void on_limit(void *arg)
{
    ruya_bus_say("the console took too long");
    finish(arg, -EIO, NULL);
}

static void set_limit(ruya_roms_ask *ask)
{
    ruya_bus_later(&ask->limit, WORK_MS, on_limit, ask);
}

/* ---- Reading records. A negative return is an answer that is no list of records, or no memory. */

static int read_text(sd_bus_message *m, const char **out)
{
    const char *text = NULL;
    int r = ruya_sd.message_read(m, "v", "s", &text);
    if (r < 0)
        return r;
    free((char *)*out);
    *out = text[0] && strlen(text) <= MAX_TEXT ? copy(text) : NULL;
    return text[0] && strlen(text) <= MAX_TEXT && !*out ? -ENOMEM : 0;
}

static int read_hashes(sd_bus_message *m, const char **sha1)
{
    const char *name = NULL, *digits = NULL;
    int r = ruya_sd.message_enter_container(m, 'v', "a{ss}");
    if (r >= 0)
        r = ruya_sd.message_enter_container(m, 'a', "{ss}");
    while (r >= 0 && (r = ruya_sd.message_read(m, "{ss}", &name, &digits)) > 0)
        if (strcmp(name, "sha1") == 0 && is_hex(digits, SHA1_LEN)) {
            free((char *)*sha1);
            if (!(*sha1 = copy(digits)))
                return -ENOMEM;
        }
    if (r >= 0 && (r = ruya_sd.message_exit_container(m)) >= 0)
        r = ruya_sd.message_exit_container(m);
    return r;
}

/* How many there are; the names come with the fds. */
static int count_members(sd_bus_message *m, uint32_t *count)
{
    int r = ruya_sd.message_enter_container(m, 'v', "a(sta{ss})");
    if (r >= 0)
        r = ruya_sd.message_enter_container(m, 'a', "(sta{ss})");
    *count = 0;
    while (r >= 0 && (r = ruya_sd.message_at_end(m, 0)) == 0) {
        r = ruya_sd.message_skip(m, "(sta{ss})");
        ++*count;
    }
    if (r >= 0 && (r = ruya_sd.message_exit_container(m)) >= 0)
        r = ruya_sd.message_exit_container(m);
    return r;
}

/* One a{sv}. A key it does not know is left out, for the door may get more. */
static int read_record(sd_bus_message *m, ruya_rom_info *info)
{
    int r = ruya_sd.message_enter_container(m, 'a', "{sv}");
    memset(info, 0, sizeof *info);
    while (r >= 0 && (r = ruya_sd.message_enter_container(m, 'e', "sv")) > 0) {
        const char *key = NULL;
        r = ruya_sd.message_read(m, "s", &key);
        if (r < 0)
            break;
        if (strcmp(key, "id") == 0)
            r = read_text(m, &info->id);
        else if (strcmp(key, "title") == 0)
            r = read_text(m, &info->title);
        else if (strcmp(key, "system") == 0)
            r = read_text(m, &info->system);
        else if (strcmp(key, "region") == 0)
            r = read_text(m, &info->region);
        else if (strcmp(key, "hashes") == 0)
            r = read_hashes(m, &info->sha1);
        else if (strcmp(key, "header") == 0)
            r = ruya_sd.message_read(m, "v", "u", &info->header);
        else if (strcmp(key, "discs") == 0)
            r = ruya_sd.message_read(m, "v", "u", &info->discs);
        else if (strcmp(key, "available") == 0)
            r = ruya_sd.message_read(m, "v", "b", &info->available);
        else if (strcmp(key, "identified") == 0)
            r = ruya_sd.message_read(m, "v", "b", &info->identified);
        else if (strcmp(key, "members") == 0)
            r = count_members(m, &info->members);
        else
            r = ruya_sd.message_skip(m, "v");
        if (r >= 0)
            r = ruya_sd.message_exit_container(m);
    }
    if (r >= 0)
        r = ruya_sd.message_exit_container(m);
    if (r < 0)
        info_clear(info);
    return r;
}

/* 1 when the record can be a ROM; what in it cannot be is made "not known". */
static int check_record(ruya_rom_info *info)
{
    if (!is_hex(info->id, ENTRY_ID_LEN) || info->members < 1 || info->members > RUYA_ROMS_MAX_MEMBERS)
        return 0;
    if (info->system && !valid_system(info->system)) {
        free((char *)info->system);
        info->system = NULL;
    }
    if (info->members > 1)
        info->header = 0;
    if (info->discs < 1 || info->discs >= info->members)
        info->discs = 1;
    return 1;
}

/* Adds the answer's records to ask->page. How many records came (also those that cannot be), or negative. */
static int read_page(ruya_roms_ask *ask, sd_bus_message *m)
{
    int came = 0, r = ruya_sd.message_enter_container(m, 'a', "a{sv}");
    while (r >= 0 && (r = ruya_sd.message_at_end(m, 0)) == 0) {
        ruya_rom_info info;
        if (++came > PAGE)
            return -EIO;
        if (ask->page_count == ask->page_room) {
            size_t room = ask->page_room ? ask->page_room * 2 : 64;
            ruya_rom_info *more = realloc(ask->page, room * sizeof *more);
            if (!more)
                return -ENOMEM;
            ask->page = more;
            ask->page_room = room;
        }
        r = read_record(m, &info);
        if (r < 0)
            break;
        if (check_record(&info))
            ask->page[ask->page_count++] = info;
        else
            info_clear(&info);
    }
    return r == -ENOMEM ? r : r < 0 ? -EIO : came;
}

/* ---- Which of the held ROMs is meant. */

static int was_picked(const char *id)
{
    for (size_t i = 0; i < picked_count; i++)
        if (strcmp(picked[i], id) == 0)
            return 1;
    return 0;
}

static void remember_picked(const char *id)
{
    char (*more)[ENTRY_ID_LEN + 1];
    if (was_picked(id) || !(more = realloc(picked, (picked_count + 1) * sizeof *picked)))
        return;
    picked = more;
    memcpy(picked[picked_count++], id, sizeof *picked);
}

/* The answer's ROMs were picked; but for the one the console started this program with, when it came while the
 * question was open. The console says HeldChanged before that answer, and then nothing else is held that this process
 * did not pick (another ROM it was started with would be in ask->page too). */
static void remember_given(const ruya_roms_ask *ask, int listed)
{
    int others = !listed || !ask->launched || ask->given_count != 1;
    for (size_t i = 0; !others && i < ask->page_count; i++)
        others = strcmp(ask->page[i].id, ask->given[0]) != 0 && !was_picked(ask->page[i].id);
    for (size_t i = 0; others && i < ask->given_count; i++)
        remember_picked(ask->given[i]);
}

/* The place of the ROM in the caller's wish: 0 is best, -1 is none of them. */
static int rank(const ruya_roms_ask *ask, const ruya_rom_info *info, int answered)
{
    int place = 0;
    if (answered) { /* the ids are the console's word; the first one is meant, or for a hash the best */
        while ((size_t)place < ask->given_count && strcmp(ask->given[place], info->id) != 0)
            place++;
        if ((size_t)place == ask->given_count)
            return -1;
        if (ask->kind != HASH)
            return place;
    } else {
        if (ask->system[0] && (!info->system || strcmp(info->system, ask->system) != 0))
            return -1;
        if (ask->kind != HASH)
            return was_picked(info->id) ? -1 : 0;
    }
    for (place = 0; info->sha1 && (size_t)place < ask->sha1_count; place++)
        if (strcmp(ask->sha1s[place], info->sha1) == 0)
            return place;
    return -1;
}

/* Takes the ROM that is meant out of ask->page into ask->found: 1, or 0 when none is. What the player picked is meant
 * also when its drive is away. Where nobody picked, or for a hash, one that can be opened goes first. */
static int choose(ruya_roms_ask *ask, int answered)
{
    ruya_rom_info *best = NULL;
    int best_rank = -1;
    const int picked_one = answered && ask->kind != HASH;
    for (size_t i = 0; i < ask->page_count; i++) {
        ruya_rom_info *info = &ask->page[i];
        int place = rank(ask, info, answered);
        if (place < 0)
            continue;
        if (best) {
            int order = picked_one ? 0 : best->available - info->available;
            if (order == 0)
                order = place - best_rank;
            if (order == 0)
                order = strcmp(info->id, best->id);
            if (order > 0)
                continue;
        }
        best = info;
        best_rank = place;
    }
    if (best) {
        info_clear(&ask->found);
        ask->found = *best;
        memset(best, 0, sizeof *best);
    }
    clear_page(ask);
    return best != NULL;
}

/* ---- The question to the player. */

static int fill_request(sd_bus_message *m, void *arg)
{
    const ruya_roms_ask *ask = arg;
    int r;
    if (ask->kind == LIST)
        return ask->system[0] ? ruya_sd.message_append(m, "sa{sv}", "system", 1, "system", "s", ask->system)
                              : ruya_sd.message_append(m, "sa{sv}", "all", 0);
    if (ask->kind != HASH)
        return ruya_sd.message_append(m, "sa{sv}", "pick", 1, "system", "s", ask->system);
    r = ruya_sd.message_append(m, "s", "hash");
    if (r >= 0)
        r = ruya_sd.message_open_container(m, 'a', "{sv}");
    if (r >= 0)
        r = ruya_sd.message_append(m, "{sv}", "system", "s", ask->system);
    if (r >= 0)
        r = ruya_sd.message_open_container(m, 'e', "sv");
    if (r >= 0)
        r = ruya_sd.message_append(m, "s", "sha1s");
    if (r >= 0)
        r = ruya_sd.message_open_container(m, 'v', "as");
    if (r >= 0)
        r = ruya_sd.message_open_container(m, 'a', "s");
    for (size_t i = 0; r >= 0 && i < ask->sha1_count; i++)
        r = ruya_sd.message_append(m, "s", ask->sha1s[i]);
    for (int i = 0; r >= 0 && i < 4; i++)
        r = ruya_sd.message_close_container(m);
    return r;
}

static void look_beside(ruya_roms_ask *ask);

static void on_requested(void *arg, int err, sd_bus_message *m)
{
    ruya_roms_ask *ask = arg;
    const char *request = NULL;
    ask->step = WORKING;
    ask->begun = 1;
    if (!err && (ruya_sd.message_read(m, "s", &request) <= 0 || !is_hex(request, ENTRY_ID_LEN)))
        err = -EIO;
    if (!err)
        memcpy(ask->request, request, sizeof ask->request);
    if (ask->ending) { /* freed before the question had a name */
        ask->step = OVER;
        if (!err)
            withdraw(ask);
        reap(ask);
        return;
    }
    if (err) {
        finish(ask, err, NULL);
        return;
    }
    ask->step = ASKED;
    ruya_bus_never(&ask->limit);
    ruya_bus_later(&ask->timer, ANSWER_MS, on_limit, ask);
    if (ask->held_changed)
        look_beside(ask);
}

static void ask_player(ruya_roms_ask *ask)
{
    ask->step = REQUESTING;
    ask->call = (ruya_bus_call){.interface = "org.ruyaos.Platform1.Roms", .member = "RequestRomAccess",
                                .fill = fill_request, .answered = on_requested, .arg = ask};
    ruya_bus_ask(&ask->call);
}

/* RomAccessResponse(request s, status s, roms as). */
static void on_response(sd_bus_message *m)
{
    const char *request = NULL, *status = NULL, *id = NULL;
    ruya_roms_ask *ask = asks;
    int err, r = ruya_sd.message_read(m, "ss", &request, &status);
    if (r <= 0)
        return;
    while (ask && (ask->step != ASKED || strcmp(ask->request, request) != 0))
        ask = ask->next;
    if (!ask)
        return;
    ask->step = WORKING; /* the question is over: nothing to withdraw */
    ruya_bus_drop(&ask->side);
    ruya_bus_never(&ask->timer);
    ruya_bus_say("the answer: %s", status);
    err = ruya_bus_status(status);
    if (err) {
        finish(ask, err, NULL);
        return;
    }
    set_limit(ask);
    if (ask->kind == LIST) {
        ask->player_asked = 1;
        ask_list(ask, ask->system[0] ? ask->system : "all", 0);
        return;
    }
    free(ask->given);
    ask->given_count = 0;
    ask->given = calloc(MAX_GIVEN, sizeof *ask->given);
    if (!ask->given) {
        finish(ask, -ENOMEM, NULL);
        return;
    }
    r = ruya_sd.message_enter_container(m, 'a', "s");
    while (r >= 0 && ask->given_count < MAX_GIVEN && (r = ruya_sd.message_read(m, "s", &id)) > 0)
        if (is_hex(id, ENTRY_ID_LEN))
            memcpy(ask->given[ask->given_count++], id, sizeof *ask->given);
    if (r < 0 || ask->given_count == 0)
        finish(ask, -EIO, NULL); /* "ok" without a ROM */
    else
        ask_list(ask, "held", 0);
}

/* ---- Lists. */

static int fill_list(sd_bus_message *m, void *arg)
{
    const ruya_roms_ask *ask = arg;
    return ruya_sd.message_append(m, "suu", ask->scope, ask->offset, (uint32_t)PAGE);
}

static int by_id(const void *a, const void *b)
{
    const ruya_rom_info *const *x = a, *const *y = b;
    int order = strcmp((*x)->id, (*y)->id);
    return order ? order : (*x > *y) - (*x < *y);
}

/* A list that grew between two pages has a ROM twice: the first stays. 0 or -ENOMEM. */
static int join_pages(ruya_roms_ask *ask)
{
    size_t kept = 0;
    ruya_rom_info **sorted = malloc((ask->page_count + 1) * sizeof(ruya_rom_info *));
    if (!sorted)
        return -ENOMEM;
    for (size_t i = 0; i < ask->page_count; i++)
        sorted[i] = &ask->page[i];
    qsort(sorted, ask->page_count, sizeof(ruya_rom_info *), by_id);
    for (size_t i = ask->page_count; i-- > 1;) /* from the end: the one before it is still whole */
        if (strcmp(sorted[i]->id, sorted[i - 1]->id) == 0)
            info_clear(sorted[i]);
    free(sorted);
    for (size_t i = 0; i < ask->page_count; i++)
        if (ask->page[i].id)
            ask->page[kept++] = ask->page[i];
    ask->page_count = kept;
    if (!kept)
        clear_page(ask);
    return 0;
}

/* A page of "held", of a system or of everything. */
static void on_list(void *arg, int err, sd_bus_message *m)
{
    ruya_roms_ask *ask = arg;
    int came = err ? err : read_page(ask, m);
    ask->begun = 1;
    if (ask->given_count > 0)
        remember_given(ask, came >= 0);
    if (ask->kind == LIST) {
        if (came == -EACCES && ask->may_ask && !ask->player_asked) {
            ask_player(ask);
        } else if (came < 0) {
            finish(ask, came, NULL);
        } else if (came == PAGE) {
            if (ask->offset / PAGE + 1 >= MAX_PAGES) {
                finish(ask, -EIO, NULL);
                return;
            }
            set_limit(ask);
            ask_list(ask, ask->scope, ask->offset + PAGE);
        } else {
            err = join_pages(ask);
            finish(ask, err ? err : 1, NULL);
        }
    } else if (came < 0) {
        finish(ask, came, NULL);
    } else if (choose(ask, ask->given_count > 0)) {
        ask_open(ask);
    } else if (ask->given_count > 0) {
        finish(ask, -ENOENT, NULL); /* the player gave it, and it is deleted already */
    } else if (ask->kind != STARTED) {
        ask_player(ask);
    } else if (ask->held_changed) {
        ask->held_changed = 0;
        ask_list(ask, "held", 0);
    } else if (ask->last_look) {
        finish(ask, -ENOENT, NULL);
    } else {
        ask->step = WAITING_HELD;
        ruya_bus_never(&ask->limit);
    }
}

static void ask_list(ruya_roms_ask *ask, const char *scope, uint32_t offset)
{
    ask->step = WORKING;
    ask->scope = scope;
    ask->offset = offset;
    ask->call = (ruya_bus_call){.interface = "org.ruyaos.Platform1.Roms", .member = "ListRoms", .fill = fill_list,
                                .answered = on_list, .arg = ask};
    ruya_bus_ask(&ask->call);
}

/* STARTED: the 8 seconds are over, one last look. */
static void on_launch_time(void *arg)
{
    ruya_roms_ask *ask = arg;
    ask->last_look = 1;
    if (ask->step == WAITING_HELD) {
        set_limit(ask);
        ask_list(ask, "held", 0);
    }
}

/* STARTED_OR_PICK with the question open: did the console hand us the ROM it started us with after all? Then the
 * question is not needed. */
static void on_beside(void *arg, int err, sd_bus_message *m)
{
    ruya_roms_ask *ask = arg;
    if (err || read_page(ask, m) < 0) {
        clear_page(ask); /* the question goes on */
    } else if (choose(ask, 0)) {
        withdraw(ask);
        ruya_bus_never(&ask->timer);
        set_limit(ask);
        ask_open(ask);
        return;
    }
    if (ask->held_changed)
        look_beside(ask);
}

static void look_beside(ruya_roms_ask *ask)
{
    ask->held_changed = 0;
    ask->scope = "held";
    ask->offset = 0;
    ask->side = (ruya_bus_call){.interface = "org.ruyaos.Platform1.Roms", .member = "ListRoms", .fill = fill_list,
                                .answered = on_beside, .arg = ask};
    ruya_bus_ask(&ask->side);
}

static void on_held_changed(void)
{
    for (ruya_roms_ask *ask = asks; ask; ask = ask->next) {
        ask->launched = 1;
        if (ask->step == OVER || ask->ending || (ask->kind != STARTED && ask->kind != STARTED_OR_PICK))
            continue;
        if (ask->step == WAITING_HELD) {
            set_limit(ask);
            ask_list(ask, "held", 0);
        } else if (ask->step == ASKED && !ruya_bus_busy(&ask->side)) {
            look_beside(ask);
        } else {
            ask->held_changed = 1; /* looked at when what is on its way has come */
        }
    }
}

/* ---- Opening. */

static int fill_open(sd_bus_message *m, void *arg)
{
    return ruya_sd.message_append(m, "su", ((ruya_roms_ask *)arg)->found.id, (uint32_t)RUYA_ROMS_MAX_MEMBERS);
}

/* The answer's files as a ROM: 0 and the ROM, or a negative errno and none of its fds. */
static int read_rom(ruya_roms_ask *ask, sd_bus_message *m, ruya_rom **out)
{
    ruya_rom *rom = rom_new(RUYA_ROMS_MAX_MEMBERS);
    uint32_t count = 0;
    const char *name = NULL;
    int fd = -1, r;
    if (!rom)
        return -ENOMEM;
    r = ruya_sd.message_enter_container(m, 'a', "(sh)");
    if (r < 0)
        r = -EIO;
    while (r >= 0 && (r = ruya_sd.message_read(m, "(sh)", &name, &fd)) != 0) {
        struct stat st;
        if (r < 0 || count == RUYA_ROMS_MAX_MEMBERS || !valid_member_name(name) || strlen(name) > NAME_MAX) {
            r = -EIO;
            break;
        }
        for (uint32_t i = 0; i < count; i++)
            if (strcmp(rom->members[i].name, name) == 0)
                r = -EIO;
        /* A pipe or a device would block a core that opens it. */
        if (fstat(fd, &st) < 0 || !S_ISREG(st.st_mode))
            r = -EIO;
        if (r < 0)
            break;
        /* The message closes its own. */
        if (!(rom->members[count].name = copy(name)))
            r = -ENOMEM;
        else if ((rom->members[count].fd = fcntl(fd, F_DUPFD_CLOEXEC, 3)) < 0)
            r = errno == EMFILE || errno == EINVAL ? -EMFILE : -errno;
        count++;
    }
    rom->count = count;
    if (r >= 0 && count == 0)
        r = -EIO;
    if (r < 0) {
        ruya_roms_close(rom);
        return r;
    }
    rom->info = ask->found;
    memset(&ask->found, 0, sizeof ask->found);
    rom->info.members = count;
    *out = rom;
    return 0;
}

static void on_open(void *arg, int err, sd_bus_message *m)
{
    ruya_roms_ask *ask = arg;
    ruya_rom *rom = NULL;
    if (!err)
        err = read_rom(ask, m, &rom);
    finish(ask, err ? err : 1, rom);
}

static void ask_open(ruya_roms_ask *ask)
{
    ask->step = WORKING;
    ask->call = (ruya_bus_call){.interface = "org.ruyaos.Platform1.Roms", .member = "OpenRom", .fill = fill_open,
                                .answered = on_open, .arg = ask, .fds = 1};
    ruya_bus_ask(&ask->call);
}

/* ---- From the beginning to the end. */

static void on_signal(const char *member, sd_bus_message *m)
{
    if (strcmp(member, "RomAccessResponse") == 0)
        on_response(m);
    else if (strcmp(member, "HeldChanged") == 0)
        on_held_changed();
}

/* The service has forgotten every question and every ROM "only this time". An ask it had seen begins again. */
static void on_left(void)
{
    ruya_roms_ask *next;
    for (ruya_roms_ask *ask = asks; ask; ask = next) {
        next = ask->next;
        ruya_bus_drop(&ask->cancel);
        if (ask->step == REQUESTING && ask->ending)
            ask->step = OVER;
        if (ask->step == OVER) {
            reap(ask);
            continue;
        }
        if (!ask->begun && !ruya_bus_sent(&ask->call))
            continue; /* its first call goes to the new one */
        ruya_bus_drop(&ask->call);
        ruya_bus_drop(&ask->side);
        ruya_bus_never(&ask->timer);
        ask->step = WORKING;
        if (++ask->restarts > MAX_RESTARTS)
            finish(ask, -EIO, NULL);
        else
            ask_begin(ask);
    }
}

/* The service still has our question, but its answer may have been lost: the old one is withdrawn and asked anew. What
 * came between a request and its answer has no name: when the service took that request, the next one is "busy". */
static void on_lost(void)
{
    ruya_roms_ask *next;
    for (ruya_roms_ask *ask = asks; ask; ask = next) {
        next = ask->next;
        if (ask->step == REQUESTING && ask->ending) {
            ask->step = OVER;
            ruya_bus_drop(&ask->call);
            reap(ask);
        } else if (ask->step == WAITING_HELD) {
            set_limit(ask);
            ask_list(ask, "held", 0);
        } else if (ask->step == ASKED) {
            ruya_bus_drop(&ask->side);
            if (++ask->restarts > MAX_RESTARTS) {
                finish(ask, -EIO, NULL);
                continue;
            }
            ruya_bus_never(&ask->timer);
            withdraw(ask);
            ask_begin(ask);
        }
    }
}

static ruya_bus_part part = {
    .interface = "org.ruyaos.Platform1.Roms", .signal = on_signal, .left = on_left, .lost = on_lost};

static void ask_begin(ruya_roms_ask *ask)
{
    ask->step = WORKING;
    ask->given_count = 0;
    ask->begun = ask->held_changed = ask->launched = ask->last_look = ask->player_asked = 0;
    clear_page(ask);
    if (ask->kind != OPEN)
        info_clear(&ask->found);
    if (!ask->limit.on)
        set_limit(ask);
    switch (ask->kind) {
    case STARTED:
        ruya_bus_later(&ask->timer, LAUNCH_MS, on_launch_time, ask);
        ask_list(ask, "held", 0);
        break;
    case STARTED_OR_PICK:
    case HASH:
        ask_list(ask, "held", 0);
        break;
    case PICK:
        ask_player(ask);
        break;
    case LIST:
        ask_list(ask, ask->system[0] ? ask->system : "all", 0);
        break;
    default:
        ask_open(ask);
    }
}

/* Posted by the game's thread. */
static void step_begin(void *arg)
{
    ruya_roms_ask *ask = arg;
    ruya_bus_join(&part);
    ask->next = asks;
    asks = ask;
    ask_begin(ask);
}

static void step_end(void *arg)
{
    ruya_roms_ask *ask = arg;
    ask->ending = 1;
    if (ask->step == ASKED)
        withdraw(ask);
    /* A request on the wire: its answer has the name of the question to withdraw (on_requested). */
    if (ask->step != REQUESTING || !ruya_bus_sent(&ask->call)) {
        ask->step = OVER;
        ruya_bus_drop(&ask->call);
    }
    ask->call.once = 1; /* and when that answer is "busy", no question was opened: none shall be */
    ruya_bus_drop(&ask->side);
    ruya_bus_never(&ask->timer);
    ruya_bus_never(&ask->limit);
    reap(ask);
}

/* The game's thread: 0 and the ask on its way, or a negative errno and the ask is freed. */
static int start_ask(ruya_roms_ask *ask, ruya_roms_ask **out)
{
    int r = ruya_bus_forked() ? -ECHILD : 0;
    if (r == 0) {
        ruya_bus_lock();
        if (running >= MAX_ASKS || (shows_card(ask) && running_cards > 0)) {
            r = -EBUSY;
        } else {
            running++;
            running_cards += shows_card(ask);
        }
        ruya_bus_unlock();
    }
    if (r < 0) {
        ruya_roms_ask_free(ask);
        return r;
    }
    ask->pid = getpid();
    ask->local = 0;
    r = ruya_bus_post(&ask->begin, step_begin, ask);
    if (r < 0) { /* no thread, so no memory or no fd: the ask is over */
        ruya_bus_lock();
        running--;
        running_cards -= shows_card(ask);
        ruya_bus_unlock();
        ask->local = 1;
        ask->result = r == -EAGAIN ? -ENOMEM : r;
    }
    *out = ask;
    return 0;
}

static int ask_forked(const ruya_roms_ask *ask)
{
    return !ask->local && ask->pid != getpid();
}

static void lock_ask(const ruya_roms_ask *ask)
{
    if (!ask->local)
        ruya_bus_lock();
}

static void unlock_ask(const ruya_roms_ask *ask)
{
    if (!ask->local)
        ruya_bus_unlock();
}
#else
/* ---- Not Linux: no console, no thread, and every ask is over when it begins. */

static int start_ask(ruya_roms_ask *ask, ruya_roms_ask **out)
{
    ask->result = -ENOSYS;
    *out = ask;
    return 0;
}

static int ask_forked(const ruya_roms_ask *ask)
{
    (void)ask;
    return 0;
}

static void lock_ask(const ruya_roms_ask *ask)
{
    (void)ask;
}

static void unlock_ask(const ruya_roms_ask *ask)
{
    (void)ask;
}
#endif

/* ---- Asking. */

/* A new ask of the system, over until start_ask: 0, -EINVAL or -ENOMEM. */
static int new_ask(enum kind kind, const char *system, int any_system, ruya_roms_ask **ask, ruya_roms_ask **out)
{
    if (!out)
        return -EINVAL;
    *out = NULL;
    if (!(system ? valid_system(system) : any_system))
        return -EINVAL;
    *ask = calloc(1, sizeof **ask);
    if (!*ask)
        return -ENOMEM;
    (*ask)->kind = kind;
    (*ask)->local = 1;
    if (system)
        memcpy((*ask)->system, system, strlen(system) + 1);
    return 0;
}

int ruya_roms_started(const char *system, ruya_roms_ask **out)
{
    ruya_roms_ask *ask;
    int r = new_ask(STARTED, system, 1, &ask, out);
    return r < 0 ? r : start_ask(ask, out);
}

int ruya_roms_started_or_pick(const char *system, ruya_roms_ask **out)
{
    ruya_roms_ask *ask;
    int r = new_ask(STARTED_OR_PICK, system, 0, &ask, out);
    return r < 0 ? r : start_ask(ask, out);
}

int ruya_roms_pick(const char *system, ruya_roms_ask **out)
{
    ruya_roms_ask *ask;
    int r = new_ask(PICK, system, 0, &ask, out);
    return r < 0 ? r : start_ask(ask, out);
}

int ruya_roms_hash(const char *system, const char *const *sha1s, size_t count, ruya_roms_ask **out)
{
    ruya_roms_ask *ask;
    int r = new_ask(HASH, system, 0, &ask, out);
    if (r < 0)
        return r;
    if (!sha1s || count < 1 || count > RUYA_ROMS_MAX_SHA1S)
        r = -EINVAL;
    else if (!(ask->sha1s = calloc(count, sizeof *ask->sha1s)))
        r = -ENOMEM;
    for (size_t i = 0; r == 0 && i < count; i++) {
        char *lower = ask->sha1s[ask->sha1_count];
        size_t at = 0;
        for (; sha1s[i] && sha1s[i][at] && at < SHA1_LEN; at++)
            lower[at] = sha1s[i][at] >= 'A' && sha1s[i][at] <= 'F' ? (char)(sha1s[i][at] - 'A' + 'a') : sha1s[i][at];
        if (at != SHA1_LEN || !is_hex(lower, SHA1_LEN) || sha1s[i][at])
            r = -EINVAL;
        /* The door wants each once. */
        for (at = 0; at < ask->sha1_count && strcmp(ask->sha1s[at], lower) != 0; at++)
            ;
        if (at == ask->sha1_count)
            ask->sha1_count++;
    }
    if (r < 0) {
        ruya_roms_ask_free(ask);
        return r;
    }
    return start_ask(ask, out);
}

int ruya_roms_list(const char *system, int may_ask, ruya_roms_ask **out)
{
    ruya_roms_ask *ask;
    int r = new_ask(LIST, system, 1, &ask, out);
    if (r < 0)
        return r;
    ask->may_ask = may_ask != 0;
    return start_ask(ask, out);
}

int ruya_roms_open(const ruya_rom_info *info, ruya_roms_ask **out)
{
    ruya_roms_ask *ask;
    int r = new_ask(OPEN, NULL, info && is_hex(info->id, ENTRY_ID_LEN), &ask, out);
    if (r < 0)
        return r;
#ifdef __linux__
    r = info_copy(&ask->found, info);
    if (r < 0) {
        ruya_roms_ask_free(ask);
        return r;
    }
#endif
    return start_ask(ask, out);
}

/* 1 and the ROM in the ask, or a negative errno. */
static int rom_from_path(ruya_roms_ask *ask, const char *path)
{
    const char *name = path + strlen(path);
    ruya_rom *rom;
    int fd = open_file(path);
    if (fd < 0)
        return fd;
    while (name > path && name[-1] != '/'
#ifdef _WIN32
           && name[-1] != '\\'
#endif
    )
        name--;
    rom = rom_new(1);
    if (!rom) {
        close_fd(fd);
        return -ENOMEM;
    }
    rom->members[0].fd = fd;
    rom->members[0].name = copy(name);
    rom->path = copy(path);
    rom->info.members = 1;
    rom->info.available = 1;
    if (!rom->members[0].name || !rom->path) {
        ruya_roms_close(rom);
        return -ENOMEM;
    }
    ask->rom = rom;
    return 1;
}

int ruya_roms_from_path(const char *path, ruya_roms_ask **out)
{
    ruya_roms_ask *ask;
    int r = new_ask(FROM_PATH, NULL, path && path[0], &ask, out);
    if (r < 0)
        return r;
    ask->result = rom_from_path(ask, path);
    *out = ask;
    return 0;
}

/* ---- The answer. */

int ruya_roms_poll(ruya_roms_ask *ask)
{
    return ask ? ruya_roms_wait(ask, 0) : -EINVAL;
}

int ruya_roms_wait(ruya_roms_ask *ask, int ms)
{
    int result;
    if (!ask)
        return -EINVAL;
    if (ask_forked(ask))
        return -ECHILD;
    lock_ask(ask);
#ifdef __linux__
    if (ask->result == 0 && ms != 0) {
        const int64_t until = ms < 0 ? -1 : ruya_bus_clock() + ms;
        while (ask->result == 0 && ruya_bus_wait(until))
            ;
    }
#else
    (void)ms; /* every ask is over */
#endif
    result = ask->result;
    unlock_ask(ask);
    return result;
}

int ruya_roms_take(ruya_roms_ask *ask, ruya_rom **out)
{
    int r;
    if (!out)
        return -EINVAL;
    *out = NULL;
    r = ruya_roms_poll(ask);
    if (r <= 0)
        return r ? r : -EAGAIN;
    lock_ask(ask);
    *out = ask->rom;
    ask->rom = NULL;
    unlock_ask(ask);
    return *out ? 0 : -EINVAL;
}

int ruya_roms_take_list(ruya_roms_ask *ask, ruya_rom_info **list, size_t *count)
{
    int r;
    if (list)
        *list = NULL;
    if (count)
        *count = 0;
    if (!list || !count)
        return -EINVAL;
    r = ruya_roms_poll(ask);
    if (r <= 0)
        return r ? r : -EAGAIN;
    lock_ask(ask);
    r = ask->kind == LIST && !ask->taken ? 0 : -EINVAL;
    if (r == 0) {
        *list = ask->list;
        *count = ask->list_count;
        ask->list = NULL;
        ask->taken = 1;
    }
    unlock_ask(ask);
    return r;
}

const ruya_rom_info *ruya_roms_ask_info(ruya_roms_ask *ask)
{
#ifdef __linux__
    /* The thread is done with `found` once there is a result. */
    if (ask && ruya_roms_poll(ask) < 0 && !ask_forked(ask) && ask->found.id)
        return &ask->found;
#endif
    (void)ask;
    return NULL;
}

void ruya_roms_list_free(ruya_rom_info *list, size_t count)
{
    for (size_t i = 0; list && i < count; i++)
        info_clear(&list[i]);
    free(list);
}

void ruya_roms_ask_free(ruya_roms_ask *ask)
{
    ruya_rom *rom;
    ruya_rom_info *list;
    size_t count;
    if (!ask || ask_forked(ask))
        return; /* in a child of fork() the ask is the parent's */
    lock_ask(ask);
    rom = ask->rom;
    list = ask->list;
    count = ask->list_count;
    ask->rom = NULL;
    ask->list = NULL;
#ifdef __linux__
    if (!ask->local && ask->result == 0) {
        running--;
        running_cards -= shows_card(ask);
    }
#endif
    ask->freed = 1;
    unlock_ask(ask);
    ruya_roms_close(rom);
    ruya_roms_list_free(list, count);
#ifdef __linux__
    if (!ask->local) {
        ruya_bus_post(&ask->end, step_end, ask); /* the thread is there, so this cannot fail */
        return;
    }
    info_clear(&ask->found);
#endif
    free(ask->sha1s);
    free(ask);
}

/* ---- An open ROM. */

const ruya_rom_info *ruya_roms_info(const ruya_rom *rom)
{
    return rom ? &rom->info : NULL;
}

int ruya_roms_path(ruya_rom *rom, const char **path)
{
    if (path)
        *path = NULL;
    if (!rom || !path)
        return -EINVAL;
#ifdef __linux__
    if (!rom->path) {
        static atomic_uint number;
        char name[FOLDER_NAME], at[PATH_MAX];
        int r;
        snprintf(name, sizeof name, "%s.%d.%u", rom->info.id, (int)getpid(), atomic_fetch_add(&number, 1) + 1);
        r = folder_make(name, rom->members, rom->count, at, sizeof at);
        if (r < 0) {
            ruya_bus_say("cannot make the ROM's folder: %s", strerror(-r));
            return r == -ENOMEM || r == -EMFILE ? r : -EIO;
        }
        rom->folder_pid = getpid();
        rom->folder = copy(name);
        rom->path = rom->folder ? copy(at) : NULL;
        if (!rom->path) {
            folder_release(name, NULL, 0);
            free(rom->folder);
            rom->folder = NULL;
            return -ENOMEM;
        }
    }
#endif
    *path = rom->path;
    return 0;
}

const char *ruya_roms_member_name(const ruya_rom *rom, uint32_t member)
{
    return rom && member < rom->count ? rom->members[member].name : NULL;
}

int ruya_roms_read(ruya_rom *rom, uint32_t member, size_t max, void **data, size_t *len)
{
    int64_t size, got = 0, r = 1;
    char *buffer;
    if (data)
        *data = NULL;
    if (len)
        *len = 0;
    if (!rom || member >= rom->count || !data || !len)
        return -EINVAL;
    size = file_size(rom->members[member].fd);
    if (size < 0)
        return (int)size;
    if ((uint64_t)size > max || (uint64_t)size >= SIZE_MAX)
        return -EFBIG;
    buffer = malloc((size_t)size + 1); /* the byte more shows a file that grows, and an empty one is no NULL */
    if (!buffer)
        return -ENOMEM;
    while (got <= size && (r = read_at(rom->members[member].fd, buffer + got, (size_t)(size + 1 - got), got)) > 0)
        got += r;
    if (r >= 0 && got != size)
        r = -EIO; /* it is being written, or its drive is failing */
    if (r < 0) {
        free(buffer);
        return (int)r;
    }
    *data = buffer;
    *len = (size_t)size;
    return 0;
}

int ruya_roms_fd(const ruya_rom *rom, uint32_t member)
{
    if (!rom || member >= rom->count)
        return -EINVAL;
#ifdef _WIN32
    return -ENOSYS;
#else
    return rom->members[member].fd;
#endif
}

void ruya_roms_close(ruya_rom *rom)
{
    if (!rom)
        return;
#ifdef __linux__
    if (rom->folder && rom->folder_pid == getpid()) {
        int r = folder_release(rom->folder, rom->members, rom->count);
        if (r < 0)
            ruya_bus_say("the ROM's folder stays: %s", strerror(-r)); /* a core wrote a file into it */
    }
#endif
    for (uint32_t i = 0; i < rom->count; i++) {
        if (rom->members[i].fd >= 0)
            close_fd(rom->members[i].fd);
        free((char *)rom->members[i].name);
    }
    info_clear(&rom->info);
    free(rom->folder);
    free(rom->path);
    free(rom);
}
