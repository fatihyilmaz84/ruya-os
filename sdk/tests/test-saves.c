/* SPDX-License-Identifier: CC0-1.0 */
/*
 * The test of ruya-saves.c: `make test`. The Makefile links it with --wrap, so every system call the
 * library makes goes through a __wrap_ function here, which writes it in a log and can fail it, kill
 * the process after it, or do something else first. tests/check-calls.sh keeps that list complete.
 *
 * What a power cut leaves is modelled, not tried: the wrappers of fsync keep a second copy of what
 * was synced (the disk below), and after every kill the test also reads the save from
 *   - only what was synced: file contents and folder entries both;
 *   - every folder entry there is, but only the synced contents (entries that overtake the data).
 * A real disk can lie about fsync; no test here can see that.
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <ftw.h>
#include <limits.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include "../ruya-saves.h"
#include "temp-folder.h"

#define CHECK(x) ((x) ? (void)0 : failed(__LINE__, #x))
#define LEN(a) (sizeof(a) / sizeof *(a))

static char work[PATH_MAX - 512]; /* the test's own folder */
static char save1[PATH_MAX], state1[PATH_MAX]; /* the folder of the save slot1 and of the state slot1 */
static const char *what = "";                  /* the case that runs, for a failure's message */

static void failed(int line, const char *text)
{
    fprintf(stderr, "test-saves: line %d: %s (%s)\n", line, text, what);
    exit(1);
}

static const char *in(const char *format, ...) /* a path; the last eight stay valid */
{
    static char buf[8][PATH_MAX];
    static int next;
    char *out = buf[next++ % 8];
    va_list ap;
    va_start(ap, format);
    vsnprintf(out, PATH_MAX, format, ap);
    va_end(ap);
    return out;
}

/* --- The wrappers ------------------------------------------------------------------------------ */

static struct {
    int on;            /* 0: only pass the calls on */
    long calls;        /* how many were made */
    long kill_after;   /* kill the process after this one */
    long fail_at;      /* fail this one with fail_errno */
    int fail_errno;
    const char *failed; /* the call that was failed */
    char failed_name[64]; /* what an openat that was failed was to open */
    int stutter;       /* write 7 bytes at a time, and be interrupted before each */
    int disk;          /* keep the copy of what was synced */
    void (*on_data)(void); /* called once, before a data file is opened */
    void (*on_lock)(void); /* called once, before a slot is locked */
    char log[4096];    /* the calls that change something, one per line */
} t;

int __real_open(const char *, int, ...);
int __real_openat(int, const char *, int, ...);
int __real_mkdirat(int, const char *, mode_t);
int __real_unlinkat(int, const char *, int);
int __real_renameat(int, const char *, int, const char *);
ssize_t __real_read(int, void *, size_t);
ssize_t __real_write(int, const void *, size_t);
int __real_fsync(int);
int __real_close(int);
int __real_flock(int, int);
int __real_fstat(int, struct stat *);
int __real_fstatat(int, const char *, struct stat *, int);
DIR *__real_fdopendir(int);
struct dirent *__real_readdir(DIR *);
int __real_closedir(DIR *);

/* The path of an open file below the data folder: "saves/main/slot1". */
static const char *name_of(int fd)
{
    static char path[PATH_MAX];
    ssize_t n = readlink(in("/proc/self/fd/%d", fd), path, sizeof path - 1);
    const char *data;
    path[n > 0 ? n : 0] = '\0';
    data = strstr(path, "/data");
    return !data ? path : data[5] ? data + 6 : "$XDG_DATA_HOME";
}

static void note(const char *call, int dir, const char *name)
{
    size_t len = strlen(t.log), room = sizeof t.log - len;
    if (t.on)
        CHECK((size_t)snprintf(t.log + len, room, "%s %s%s%s\n", call, name_of(dir), name ? "/" : "", name ? name : "") < room);
}

/* Before a call: 1 when it must fail. */
static int fails(const char *call)
{
    if (!t.on || t.calls + 1 != t.fail_at)
        return 0;
    t.calls++;
    t.failed = call;
    errno = t.fail_errno;
    return 1;
}

static void run_once(void (**hook)(void)) /* what another thread does just then */
{
    void (*now)(void) = *hook;
    if (!t.on || !now)
        return;
    *hook = NULL;
    t.on = 0;
    now();
    t.on = 1;
}

static void made(void) /* after a call */
{
    if (t.on && ++t.calls == t.kill_after)
        kill(getpid(), SIGKILL);
}

/* --- The disk: what was synced, by inode ------------------------------------------------------- */

static void copy(const char *from, const char *to)
{
    char buf[4096];
    size_t n;
    FILE *in_file = fopen(from, "rb"), *out_file = fopen(to, "wb");
    CHECK(out_file);
    while (in_file && (n = fread(buf, 1, sizeof buf, in_file)) > 0)
        CHECK(fwrite(buf, 1, n, out_file) == n);
    if (in_file)
        fclose(in_file);
    fclose(out_file);
}

static const char *on_disk(char kind, ino_t ino)
{
    return in("%s/disk/%c%llu", work, kind, (unsigned long long)ino);
}

/* Lists a folder: one "<d or f> <inode> <name>" per line. */
static void list_folder(const char *path, const char *to)
{
    DIR *d = opendir(path);
    FILE *f = fopen(to, "w");
    struct dirent *e;
    struct stat st;
    CHECK(d && f);
    while ((e = __real_readdir(d)) != NULL) {
        if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0)
            continue;
        CHECK(lstat(in("%s/%s", path, e->d_name), &st) == 0);
        fprintf(f, "%c %llu %s\n", S_ISDIR(st.st_mode) ? 'd' : 'f', (unsigned long long)st.st_ino, e->d_name);
    }
    fclose(f);
    __real_closedir(d);
}

static void disk_sync(const char *path, int below) /* path is on the disk now, as it is */
{
    struct stat st;
    CHECK(stat(path, &st) == 0);
    if (!S_ISDIR(st.st_mode)) {
        copy(path, on_disk('f', st.st_ino));
        return;
    }
    list_folder(path, on_disk('d', st.st_ino));
    if (below) {
        char name[256], kind;
        FILE *f = fopen(on_disk('d', st.st_ino), "r");
        while (f && fscanf(f, "%c %*u %255s\n", &kind, name) == 2) {
            char child[PATH_MAX];
            snprintf(child, sizeof child, "%s/%s", path, name);
            disk_sync(child, 1);
        }
        fclose(f);
    }
}

/* Builds in `to` what a power cut leaves of the folder `path`: the entries that were synced (or, with
 * `all_entries`, those there are), each file with the contents that were synced, else empty. */
static void after_power_cut(const char *path, ino_t ino, const char *to, int all_entries)
{
    unsigned long long child_ino;
    char name[256], kind, list[PATH_MAX];
    FILE *f;
    CHECK(mkdir(to, 0700) == 0);
    snprintf(list, sizeof list, "%s", on_disk('d', ino));
    if (all_entries) {
        snprintf(list, sizeof list, "%s.now", to);
        list_folder(path, list);
    }
    f = fopen(list, "r");
    while (f && fscanf(f, "%c %llu %255s\n", &kind, &child_ino, name) == 3) {
        char from_path[PATH_MAX], to_path[PATH_MAX];
        snprintf(from_path, sizeof from_path, "%s/%s", path, name);
        snprintf(to_path, sizeof to_path, "%s/%s", to, name);
        if (kind == 'd')
            after_power_cut(from_path, (ino_t)child_ino, to_path, all_entries);
        else
            copy(on_disk('f', (ino_t)child_ino), to_path);
    }
    if (f)
        fclose(f);
}

int __wrap_open(const char *path, int flags, ...)
{
    int fd;
    if (fails("open"))
        return -1;
    fd = __real_open(path, flags, 0600);
    made();
    return fd;
}

int __wrap_openat(int dir, const char *name, int flags, ...)
{
    struct stat st;
    int fd;
    if (strncmp(name, "data-", 5) == 0)
        run_once(&t.on_data);
    if (fails(flags & O_CREAT ? "create" : "openat")) {
        snprintf(t.failed_name, sizeof t.failed_name, "%.63s", name);
        return -1;
    }
    fd = __real_openat(dir, name, flags, 0600);
    if (fd >= 0 && (flags & O_CREAT)) {
        note("create", dir, name);
        if (t.on && t.disk && __real_fstat(fd, &st) == 0)
            unlink(on_disk('f', st.st_ino)); /* the inode of a deleted file may be used again */
    }
    made();
    return fd;
}

int __wrap_mkdirat(int dir, const char *name, mode_t mode)
{
    struct stat st;
    int r;
    if (fails("mkdirat"))
        return -1;
    r = __real_mkdirat(dir, name, mode);
    if (r == 0) {
        note("mkdir", dir, name);
        if (t.on && t.disk && __real_fstatat(dir, name, &st, 0) == 0)
            unlink(on_disk('d', st.st_ino));
        errno = 0;
    }
    made();
    return r;
}

int __wrap_unlinkat(int dir, const char *name, int flags)
{
    int r;
    if (fails("unlinkat"))
        return -1;
    r = __real_unlinkat(dir, name, flags);
    if (r == 0)
        note(flags & AT_REMOVEDIR ? "rmdir" : "delete", dir, name);
    made();
    return r;
}

int __wrap_renameat(int from_dir, const char *from, int to_dir, const char *to)
{
    int r;
    if (fails("renameat"))
        return -1;
    r = __real_renameat(from_dir, from, to_dir, to);
    if (r == 0)
        note("rename to", to_dir, to);
    made();
    return r;
}

ssize_t __wrap_read(int fd, void *to, size_t want)
{
    ssize_t n;
    if (fails("read"))
        return -1;
    n = __real_read(fd, to, want);
    made();
    return n;
}

ssize_t __wrap_write(int fd, const void *from, size_t len)
{
    static int interrupted;
    ssize_t n;
    if (fails("write"))
        return -1;
    if (t.on && t.stutter && (interrupted = !interrupted)) {
        errno = EINTR;
        return -1;
    }
    n = __real_write(fd, from, t.on && t.stutter && len > 7 ? 7 : len);
    made();
    return n;
}

int __wrap_fsync(int fd)
{
    int r;
    if (fails("fsync"))
        return -1;
    r = __real_fsync(fd);
    note("fsync", fd, NULL);
    if (t.on && t.disk)
        disk_sync(in("/proc/self/fd/%d", fd), 0);
    made();
    return r;
}

int __wrap_close(int fd)
{
    int failed_close = fails("close"), e = errno, r = __real_close(fd); /* as Linux: the fd is gone either way */
    if (failed_close) {
        errno = e;
        return -1;
    }
    made();
    return r;
}

int __wrap_flock(int fd, int how)
{
    int r;
    run_once(&t.on_lock);
    if (fails("flock"))
        return -1;
    r = __real_flock(fd, how);
    made();
    return r;
}

int __wrap_fstat(int fd, struct stat *st)
{
    int r;
    if (fails("fstat"))
        return -1;
    r = __real_fstat(fd, st);
    made();
    return r;
}

int __wrap_fstatat(int dir, const char *name, struct stat *st, int flags)
{
    int r;
    if (fails("fstatat"))
        return -1;
    r = __real_fstatat(dir, name, st, flags);
    made();
    return r;
}

DIR *__wrap_fdopendir(int fd)
{
    DIR *d;
    if (fails("fdopendir"))
        return NULL;
    d = __real_fdopendir(fd);
    made();
    return d;
}

struct dirent *__wrap_readdir(DIR *d)
{
    struct dirent *e;
    if (fails("readdir"))
        return NULL;
    e = __real_readdir(d);
    made();
    return e;
}

int __wrap_closedir(DIR *d)
{
    int r = __real_closedir(d);
    made();
    return r;
}

/* --- Helpers ----------------------------------------------------------------------------------- */

static const char *file_text(const char *path)
{
    static char text[4096];
    FILE *f = fopen(path, "rb");
    CHECK(f);
    text[fread(text, 1, sizeof text - 1, f)] = '\0';
    fclose(f);
    return text;
}

static int there(const char *path)
{
    struct stat st;
    return lstat(path, &st) == 0;
}

/* Removes a file or a folder of this test: only ever one inside its own mkdtemp folder. */
static void remove_tree(const char *path)
{
    size_t len = strlen(work);
    CHECK(len > 0 && strncmp(path, work, len) == 0 && (path[len] == '/' || !path[len]) && !strstr(path, "/.."));
    if (there(path))
        CHECK(nftw(path, temp_remove, 16, FTW_DEPTH | FTW_PHYS) == 0);
}

static void new_data(void) /* an empty data folder, and an empty disk */
{
    remove_tree(in("%s/data", work));
    remove_tree(in("%s/disk", work));
    CHECK(mkdir(in("%s/data", work), 0700) == 0 && mkdir(in("%s/disk", work), 0700) == 0);
}

static ruya_saves *open_in(const char *folder)
{
    static const char *const accepts[] = {"core-1", "core-2", NULL};
    ruya_saves_options options = {.accepts = accepts};
    ruya_saves *s = NULL;
    CHECK(setenv("XDG_DATA_HOME", in("%s/%s", work, folder), 1) == 0);
    CHECK(ruya_saves_open(NULL, &options, &s) == 0 && s);
    return s;
}

static ruya_saves *open_data(void)
{
    return open_in("data");
}

static void put(const char *path, const char *text)
{
    FILE *f = fopen(path, "wb");
    CHECK(f && fputs(text, f) >= 0 && fclose(f) == 0);
}

/* The names in a folder, sorted, one space after each. */
static const char *names(const char *path)
{
    static char out[4096];
    struct dirent **list;
    int n = scandir(path, &list, NULL, alphasort);
    out[0] = '\0';
    for (int i = 0; i < n; i++) {
        if (list[i]->d_name[0] != '.')
            snprintf(out + strlen(out), sizeof out - strlen(out), "%s ", list[i]->d_name);
        free(list[i]);
    }
    if (n >= 0)
        free(list);
    return out;
}

static int open_fds(void)
{
    DIR *d = opendir("/proc/self/fd");
    int n = 0;
    while (readdir(d))
        n++;
    closedir(d);
    return n;
}

static int write_text(ruya_saves *s, const char *slot, const char *text)
{
    ruya_save_info i = {.kind = RUYA_SAVE, .slot = slot, .title = text};
    return ruya_saves_write(s, &i, text, strlen(text));
}

/* What a read gives: "<result> <text>", or only the negative result. */
static const char *read_text(ruya_saves *s, ruya_save_kind kind, const char *slot)
{
    static char out[256];
    size_t len = 99;
    void *data = out;
    int r = ruya_saves_read(s, kind, slot, &data, &len);
    CHECK(r >= 0 ? data != NULL : data == NULL && len == 0);
    if (r < 0)
        snprintf(out, sizeof out, "%s", strerror(-r));
    else
        snprintf(out, sizeof out, "%d %.*s", r, (int)len, (char *)data);
    free(data);
    return out;
}

static int same(const char *a, const char *b)
{
    if (strcmp(a, b) == 0)
        return 1;
    fprintf(stderr, "test-saves: '%s' is not '%s'\n", a, b);
    return 0;
}

/* A picture that is one only by its first bytes, which is all the library reads. */
static const unsigned char *png(unsigned w, unsigned h)
{
    static unsigned char p[RUYA_PICTURE_MAX_BYTES + 1];
    memcpy(p, "\x89PNG\r\n\x1a\n\0\0\0\rIHDR", 16);
    p[16] = 0, p[17] = 0, p[18] = (unsigned char)(w >> 8), p[19] = (unsigned char)w;
    p[20] = 0, p[21] = 0, p[22] = (unsigned char)(h >> 8), p[23] = (unsigned char)h;
    return p;
}

/* --- A write or a delete that is cut, or fails, at every system call ----------------------------- */

#define NONE "No such file or directory"

struct change {
    const char *name;
    ruya_save_kind kind;
    void (*before)(ruya_saves *s);
    int (*change)(ruya_saves *s);
    const char *old_read, *new_read; /* read_text before and after it */
};

static void before_nothing(ruya_saves *s)
{
    (void)s;
}

static void before_one(ruya_saves *s)
{
    CHECK(write_text(s, "slot1", "one") == 0);
}

static void before_two(ruya_saves *s)
{
    before_one(s);
    CHECK(write_text(s, "slot1", "two") == 0);
}

static void before_damaged(ruya_saves *s)
{
    before_two(s);
    put(in("%s/data/saves/main/slot1/data-2", work), "owt");
}

static void before_folder(ruya_saves *s) /* a first write that was cut right after its folder */
{
    (void)s;
    CHECK(mkdir(in("%s/data/saves", work), 0700) == 0 && mkdir(in("%s/data/saves/main", work), 0700) == 0 &&
          mkdir(in("%s/data/saves/main/slot1", work), 0700) == 0);
    remove_tree(in("%s/disk", work)); /* and none of it is on the disk */
    CHECK(mkdir(in("%s/disk", work), 0700) == 0);
}

static void before_state(ruya_saves *s)
{
    ruya_save_info i = {.kind = RUYA_STATE, .slot = "slot1", .compat = "core-1"};
    CHECK(ruya_saves_write(s, &i, "one", 3) == 0);
}

static int change_write(ruya_saves *s)
{
    return write_text(s, "slot1", "new");
}

static int change_with_picture(ruya_saves *s)
{
    ruya_save_info i = {.kind = RUYA_SAVE, .slot = "slot1", .picture = png(640, 360), .picture_len = 5000};
    return ruya_saves_write(s, &i, "new", 3);
}

static int change_state(ruya_saves *s)
{
    ruya_save_info i = {.kind = RUYA_STATE, .slot = "slot1", .compat = "core-2"};
    return ruya_saves_write(s, &i, "new", 3);
}

static int change_remove(ruya_saves *s)
{
    return ruya_saves_remove(s, RUYA_SAVE, "slot1");
}

static const struct change changes[] = {
    {"the first save", RUYA_SAVE, before_nothing, change_write, NONE, "0 new"},
    {"the first save, its folder left by a cut one", RUYA_SAVE, before_folder, change_write, NONE, "0 new"},
    {"the second save, with a picture", RUYA_SAVE, before_one, change_with_picture, "0 one", "0 new"},
    {"the third save", RUYA_SAVE, before_two, change_write, "0 two", "0 new"},
    {"a save over a damaged one", RUYA_SAVE, before_damaged, change_write, "1 one", "0 new"},
    {"a state", RUYA_STATE, before_state, change_state, "0 one", "0 new"},
    {"a delete", RUYA_SAVE, before_two, change_remove, "0 two", NONE},
};

/* Reads the save in `folder` as the game does at its next start: the old one or the new one, before and
 * after the sweep; then nothing is left that slot.json does not name, and a save works. 1: the new one. */
static int old_or_new(const struct change *c, const char *folder)
{
    char slot[PATH_MAX];
    ruya_saves *s = open_in(folder);
    char got[256], files[256];
    int is_new;
    snprintf(slot, sizeof slot, "%s/%s/%s/main/slot1", work, folder, c->kind == RUYA_STATE ? "states" : "saves");
    snprintf(got, sizeof got, "%s", read_text(s, c->kind, "slot1"));
    is_new = strcmp(got, c->new_read) == 0;
    if (!is_new && strcmp(got, c->old_read) != 0) {
        fprintf(stderr, "test-saves: '%s' in %s is neither '%s' nor '%s'\n", got, folder, c->old_read, c->new_read);
        failed(__LINE__, "the old or the new save");
    }
    snprintf(files, sizeof files, "%s", names(slot));
    CHECK(!strstr(files, ".tmp"));
    CHECK(strcmp(got, NONE) == 0 ? !files[0] : strstr(files, "slot.json") != NULL);
    CHECK(c->kind == RUYA_STATE ? change_state(s) == 0 : change_write(s) == 0);
    CHECK(same(read_text(s, c->kind, "slot1"), "0 new"));
    ruya_saves_close(s);
    return is_new;
}

/* A fresh start for one try: the state before the change, all of it on the disk. */
static ruya_saves *start(const struct change *c)
{
    ruya_saves *s;
    new_data();
    s = open_data();
    disk_sync(in("%s/data", work), 1);
    c->before(s);
    if (c->before != before_folder)
        disk_sync(in("%s/data", work), 1);
    return s;
}

static void test_kills(const struct change *c)
{
    static const char *const model[] = {"synced", "entries", "data"};
    int seen_new[3] = {0, 0, 0}, finished = 0;
    long k;
    for (k = 1; !finished; k++) {
        ruya_saves *s = start(c);
        struct stat st;
        int status;
        pid_t pid = fork();
        CHECK(pid >= 0);
        if (pid == 0) {
            memset(&t, 0, sizeof t);
            t.kill_after = k;
            t.disk = 1;
            t.on = 1;
            _exit(c->change(s) == 0 ? 0 : 1);
        }
        CHECK(waitpid(pid, &status, 0) == pid);
        finished = WIFEXITED(status);
        CHECK(finished ? WEXITSTATUS(status) == 0 : WTERMSIG(status) == SIGKILL);
        ruya_saves_close(s);
        CHECK(stat(in("%s/data", work), &st) == 0);
        for (int m = 0; m < 3; m++) { /* "data" is what the kill itself left; it is read last */
            int is_new;
            if (m < 2) {
                remove_tree(in("%s/%s", work, model[m]));
                after_power_cut(in("%s/data", work), st.st_ino, in("%s/%s", work, model[m]), m == 1);
            }
            is_new = old_or_new(c, model[m]);
            CHECK(is_new || !seen_new[m]); /* once the new one is there it stays */
            seen_new[m] = is_new;
        }
    }
    CHECK(seen_new[0] && seen_new[1] && seen_new[2]); /* it said "saved": it is on the disk */
    printf("  %s: killed after each of its %ld calls\n", c->name, k - 2);
}

static void test_faults(const struct change *c)
{
    static const int error[] = {ENOSPC, EIO};
    for (size_t e = 0; e < LEN(error); e++) {
        int done = 0;
        for (long k = 1; !done; k++) { /* until there is no k-th call to fail */
            ruya_saves *s = start(c);
            const char *slot = c->kind == RUYA_STATE ? state1 : save1;
            int fds, r, renamed, saved;
            char files[256];
            snprintf(files, sizeof files, "%s", names(slot));
            fds = open_fds();
            memset(&t, 0, sizeof t);
            t.fail_at = k;
            t.fail_errno = error[e];
            t.on = 1;
            r = c->change(s);
            t.on = 0;
            done = t.calls < k; /* a call that cannot fail (closedir) is no end */
            CHECK(t.failed || r == 0);
            CHECK(open_fds() == fds);
            CHECK(r == 0 || r == -EIO || r == -EBUSY || r == -ENOSPC || (r == -ENOENT && c->change == change_remove));
            renamed = strstr(t.log, "rename to") || c->change == change_remove;
            CHECK(r == 0 || renamed || same(names(slot), files)); /* a failed write leaves no file behind */
            ruya_saves_close(s);
            saved = old_or_new(c, "data");
            if (error[e] == ENOSPC && c->change != change_remove && t.failed &&
                strstr("mkdirat create write fsync", t.failed))
                CHECK(r == (renamed ? -EIO : -ENOSPC)); /* a full disk: said so, the old save is there */
            CHECK(r != 0 || saved); /* 0 is only said of a save that is there */
            if (r != 0 && c->change != change_remove) /* only -EIO, of the last sync, may leave the new one */
                CHECK(renamed ? r == -EIO : !saved);
        }
    }
}

/* --- One property each --------------------------------------------------------------------------- */

static void test_order(void)
{
    static const char *const second =
        "create saves/main/slot1/data-3\n"
        "fsync saves/main/slot1/data-3\n"
        "create saves/main/slot1/picture-3.png\n"
        "fsync saves/main/slot1/picture-3.png\n"
        "create saves/main/slot1/slot.json.tmp\n"
        "fsync saves/main/slot1/slot.json.tmp\n"
        "fsync saves/main/slot1\n"
        "rename to saves/main/slot1/slot.json\n"
        "fsync saves/main/slot1\n"
        "delete saves/main/slot1/data-1\n";
    static const char *const first =
        "mkdir $XDG_DATA_HOME/saves\n"
        "fsync $XDG_DATA_HOME\n"
        "mkdir saves/main\n"
        "fsync saves\n"
        "mkdir saves/main/slot1\n"
        "fsync saves/main\n"
        "create saves/main/slot1/data-1\n";
    static const char *const removed =
        "delete saves/main/slot1/slot.json\n"
        "fsync saves/main/slot1\n"
        "delete saves/main/slot1/";
    ruya_saves *s;
    what = "the order of the calls";
    new_data();
    s = open_data();
    memset(&t, 0, sizeof t);
    t.on = 1;
    CHECK(write_text(s, "slot1", "one") == 0);
    t.on = 0;
    CHECK(strncmp(t.log, first, strlen(first)) == 0);
    CHECK(write_text(s, "slot1", "two") == 0);
    memset(&t, 0, sizeof t);
    t.on = 1;
    CHECK(change_with_picture(s) == 0);
    t.on = 0;
    CHECK(same(t.log, second));
    /* The sweep of a start: what a killed write renamed may not be on the disk yet. */
    put(in("%s/data-9", save1), "x");
    memset(&t, 0, sizeof t);
    t.on = 1;
    ruya_saves_close(s);
    s = open_data();
    t.on = 0;
    CHECK(same(t.log, "fsync saves/main/slot1\ndelete saves/main/slot1/data-9\n"));
    memset(&t, 0, sizeof t);
    t.on = 1;
    CHECK(change_remove(s) == 0);
    t.on = 0;
    CHECK(strncmp(t.log, removed, strlen(removed)) == 0);
    CHECK(!there(in("%s/data/saves/main/slot1", work)));
    ruya_saves_close(s);
}

static void test_numbers(void)
{
    ruya_saves *s;
    const char *slot = save1;
    what = "the number of a write";
    new_data();
    s = open_data();
    before_two(s);
    CHECK(same(names(slot), "data-1 data-2 slot.json "));
    put(in("%s/data-41", slot), "x"); /* higher than slot.json says */
    put(in("%s/data-041", slot), "x");
    put(in("%s/data-99x", slot), "x");
    put(in("%s/notes.txt", slot), "x");
    CHECK(change_write(s) == 0);
    CHECK(same(names(slot), "data-041 data-2 data-42 data-99x notes.txt slot.json ")); /* only ours are swept */
    put(in("%s/picture-50.png", slot), "x");
    CHECK(change_write(s) == 0);
    CHECK(same(names(slot), "data-041 data-42 data-51 data-99x notes.txt slot.json "));
    put(in("%s/data-9007199254740992", slot), "x");
    CHECK(change_write(s) == -EIO && same(read_text(s, RUYA_SAVE, "slot1"), "0 new"));
    ruya_saves_close(s);
    s = open_data(); /* the next start sweeps it */
    CHECK(change_write(s) == 0);
    /* Every file gone, slot.json says 51 and 52: the numbers start again, and "previous" is not a new file. */
    CHECK(unlink(in("%s/data-51", slot)) == 0 && unlink(in("%s/data-52", slot)) == 0);
    CHECK(change_write(s) == 0 && same(read_text(s, RUYA_SAVE, "slot1"), "0 new"));
    CHECK(same(names(slot), "data-041 data-1 data-99x notes.txt slot.json "));
    CHECK(!strstr(file_text(in("%s/slot.json", slot)), "previous"));
    CHECK(ruya_saves_remove(s, RUYA_SAVE, "slot1") == 0);
    CHECK(same(names(slot), "data-041 data-99x notes.txt ")); /* the game's own files stay */
    CHECK(ruya_saves_remove(s, RUYA_SAVE, "slot1") == -ENOENT);
    ruya_saves_close(s);
}

static void test_damaged(void)
{
    ruya_saves *s;
    const char *slot = save1;
    what = "a damaged save";
    new_data();
    s = open_data();
    before_damaged(s); /* one, and a damaged two */
    CHECK(same(read_text(s, RUYA_SAVE, "slot1"), "1 one"));
    CHECK(write_text(s, "slot1", "three") == 0);
    CHECK(same(names(slot), "data-1 data-3 slot.json ")); /* two never became the previous one */
    put(in("%s/data-3", slot), "eerht");
    CHECK(same(read_text(s, RUYA_SAVE, "slot1"), "1 one"));
    put(in("%s/data-1", slot), "eno");
    CHECK(same(read_text(s, RUYA_SAVE, "slot1"), strerror(EBADMSG)));
    CHECK(write_text(s, "slot1", "four") == 0 && same(read_text(s, RUYA_SAVE, "slot1"), "0 four"));
    put(in("%s/slot.json", slot), "{");
    CHECK(same(read_text(s, RUYA_SAVE, "slot1"), strerror(EBADMSG)));
    CHECK(write_text(s, "slot1", "five") == 0 && same(read_text(s, RUYA_SAVE, "slot1"), "0 five"));
    ruya_saves_close(s);
}

static void test_newer_format(void)
{
    ruya_saves *s;
    ruya_save_item *list;
    size_t count;
    const char *slot = save1;
    what = "a newer format";
    new_data();
    s = open_data();
    before_one(s);
    put(in("%s/slot.json", slot), "{ \"format\": 2, \"current\": 7 }");
    put(in("%s/data-9", slot), "theirs");
    ruya_saves_close(s);
    s = open_data();
    CHECK(change_write(s) == -ENOTSUP && same(read_text(s, RUYA_SAVE, "slot1"), strerror(ENOTSUP)));
    CHECK(same(names(slot), "data-1 data-9 slot.json "));
    CHECK(ruya_saves_list(s, RUYA_SAVE, &list, &count) == 0 && count == 1);
    CHECK(!list[0].fits && !list[0].damaged && !list[0].info.compat && same(list[0].info.slot, "slot1"));
    ruya_saves_list_free(list, count);
    ruya_saves_close(s);
}

static void test_lock(void)
{
    ruya_saves *s;
    const char *slot = save1;
    int fd;
    what = "a locked slot";
    new_data();
    s = open_data();
    before_one(s);
    ruya_saves_close(s);
    put(in("%s/data-2", slot), "half"); /* another process is writing */
    put(in("%s/slot.json.tmp", slot), "{");
    fd = open(slot, O_RDONLY);
    CHECK(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0);
    s = open_data();
    CHECK(same(names(slot), "data-1 data-2 slot.json slot.json.tmp "));
    CHECK(change_write(s) == -EBUSY && ruya_saves_remove(s, RUYA_SAVE, "slot1") == -EBUSY);
    CHECK(same(read_text(s, RUYA_SAVE, "slot1"), "0 one")); /* a reader waits for nobody */
    ruya_saves_close(s);
    close(fd); /* it was killed */
    s = open_data();
    CHECK(same(names(slot), "data-1 slot.json "));
    ruya_saves_close(s);
}

static ruya_saves *racing;
static void remove_it(void)
{
    CHECK(change_remove(racing) == 0);
}

static void write_twice(void)
{
    CHECK(write_text(racing, "slot1", "two") == 0 && write_text(racing, "slot1", "three") == 0);
}

static void write_same_number(void)
{
    CHECK(unlink(in("%s/data-1", save1)) == 0 && change_write(racing) == 0);
}

static void test_two_threads(void)
{
    what = "two threads on one slot";
    new_data();
    racing = open_data();
    before_one(racing);
    memset(&t, 0, sizeof t);
    t.on_data = write_twice; /* after the reader has read slot.json, its data file goes */
    t.on = 1;
    CHECK(same(read_text(racing, RUYA_SAVE, "slot1"), "0 three"));
    t.on = 0;
    CHECK(!t.on_data);
    /* The number of the save that is replaced may come back, when its data file was lost. */
    CHECK(ruya_saves_remove(racing, RUYA_SAVE, "slot1") == 0);
    before_one(racing);
    t.on_data = write_same_number;
    t.on = 1;
    CHECK(same(read_text(racing, RUYA_SAVE, "slot1"), "0 new"));
    t.on = 0;
    CHECK(!t.on_data && same(names(save1), "data-1 slot.json "));
    /* A write whose folder is deleted before it has the lock must not land in the deleted folder. */
    t.on_lock = remove_it;
    t.on = 1;
    CHECK(change_write(racing) == -EBUSY);
    t.on = 0;
    CHECK(change_write(racing) == 0 && same(read_text(racing, RUYA_SAVE, "slot1"), "0 new"));
    ruya_saves_close(racing);
}

/* A slot folder that cannot be opened is an error of the list, which never just lacks a slot; the other
 * slots can still be written. */
static void test_unreadable_slot(void)
{
    int done = 0, errors = 0, seen = 0;
    what = "a slot that cannot be opened";
    for (long k = 1; !done; k++) {
        ruya_saves *s;
        ruya_save_item *list;
        size_t count;
        int r;
        new_data();
        s = open_data();
        before_two(s);
        CHECK(write_text(s, "slot2", "two") == 0);
        memset(&t, 0, sizeof t);
        t.fail_at = k;
        t.fail_errno = EACCES;
        t.on = 1;
        r = ruya_saves_list(s, RUYA_SAVE, &list, &count);
        t.on = 0;
        done = t.calls < k;
        CHECK(r == 0 ? count == 2 : r == -EIO && !list);
        errors += r != 0;
        ruya_saves_list_free(list, count);
        ruya_saves_close(s);
    }
    CHECK(errors >= 5); /* three folders on the way and the two slots, at least */
    done = 0;
    for (long k = 1; !done; k++) { /* the first write of a slot looks at the others, to count them */
        ruya_saves *s;
        int r;
        new_data();
        s = open_data();
        before_one(s);
        memset(&t, 0, sizeof t);
        t.fail_at = k;
        t.fail_errno = EACCES;
        t.on = 1;
        r = write_text(s, "slot2", "new");
        t.on = 0;
        done = t.calls < k;
        if (strcmp(t.failed_name, "slot1") == 0) {
            CHECK(r == 0);
            seen = 1;
        }
        ruya_saves_close(s);
    }
    CHECK(seen);
}

/* A program that is out of file handles for a moment gets an error: neither the older save as if the
 * last one were damaged, nor a list that lacks a slot, nor a write that drops the last save. */
static void test_no_handles(void)
{
    int done = 0;
    what = "no file handle left";
    for (long k = 1; !done; k++) {
        ruya_saves *s;
        ruya_save_item *list;
        const char *got;
        size_t count;
        int r;
        new_data();
        s = open_data();
        before_two(s);
        memset(&t, 0, sizeof t);
        t.fail_at = k;
        t.fail_errno = EMFILE;
        t.on = 1;
        got = read_text(s, RUYA_SAVE, "slot1");
        done = t.calls < k;
        if (t.failed && strstr("openat", t.failed))
            CHECK(same(got, strerror(ENOMEM)));
        t.on = 0;
        if (k == 1) { /* the data folder: "none" would be a new game */
            ruya_saves *none = s;
            t.calls = 0;
            t.on = 1;
            CHECK(ruya_saves_open(NULL, NULL, &none) == -ENOMEM && !none);
        }
        t.on = 1;
        t.calls = 0;
        t.failed = NULL;
        r = ruya_saves_list(s, RUYA_SAVE, &list, &count);
        done &= t.calls < k;
        if (t.failed && strstr("openat", t.failed))
            CHECK(r == -ENOMEM && !list);
        ruya_saves_list_free(list, count);
        t.calls = 0;
        t.failed = NULL;
        r = change_write(s);
        t.on = 0;
        done &= t.calls < k;
        t.fail_at = 0;
        if (!t.failed || !strstr("openat", t.failed)) { /* the kernel says EMFILE of no other call */
            ruya_saves_close(s);
            continue;
        }
        CHECK(r == 0 || same(read_text(s, RUYA_SAVE, "slot1"), "0 two"));
        if (r == 0) {
            put(in("%s/data/saves/main/slot1/data-3", work), "wen");
            CHECK(same(read_text(s, RUYA_SAVE, "slot1"), "1 two"));
        }
        ruya_saves_close(s);
    }
}

static void test_states(void)
{
    ruya_save_info i = {.kind = RUYA_STATE, .slot = "slot1"};
    static char big[(16 << 20) + 1];
    ruya_save_item *list;
    ruya_saves *s, *plain;
    size_t count;
    const char *slot = state1;
    what = "a state";
    new_data();
    s = open_data();
    CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL); /* no compat */
    i.compat = "";
    CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
    i.compat = "core-1";
    i.format_id = "sram"; /* only for a save */
    CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
    i.format_id = NULL;
    CHECK(ruya_saves_write(s, &i, "one", 3) == 0 && same(read_text(s, RUYA_STATE, "slot1"), "0 one"));
    CHECK(ruya_saves_open(NULL, NULL, &plain) == 0); /* no list: no state fits */
    CHECK(same(read_text(plain, RUYA_STATE, "slot1"), strerror(ENOTSUP)));
    i.compat = "core-3";
    CHECK(ruya_saves_write(s, &i, "three", 5) == 0);
    CHECK(same(read_text(s, RUYA_STATE, "slot1"), strerror(ENOTSUP))); /* never the older one instead */
    CHECK(ruya_saves_list(s, RUYA_STATE, &list, &count) == 0 && count == 1 && !list[0].fits && !list[0].damaged);
    CHECK(same(list[0].info.compat, "core-3"));
    ruya_saves_list_free(list, count);
    /* A save with a compat follows the same rule; one without fits every build. */
    i.kind = RUYA_SAVE;
    CHECK(ruya_saves_write(s, &i, "three", 5) == 0);
    CHECK(same(read_text(s, RUYA_SAVE, "slot1"), strerror(ENOTSUP)));
    i.compat = NULL;
    CHECK(ruya_saves_write(s, &i, "four", 4) == 0 && same(read_text(plain, RUYA_SAVE, "slot1"), "0 four"));
    /* A state of more than 16 MiB is not kept as the previous one. */
    i.kind = RUYA_STATE;
    i.compat = "core-1";
    CHECK(ruya_saves_write(s, &i, big, sizeof big - 1) == 0 && ruya_saves_write(s, &i, "a", 1) == 0);
    CHECK(same(names(slot), "data-3 data-4 slot.json "));
    CHECK(ruya_saves_write(s, &i, big, sizeof big) == 0 && ruya_saves_write(s, &i, "b", 1) == 0);
    CHECK(same(names(slot), "data-6 slot.json "));
    /* And with none kept before it, its bytes are not read to no use. */
    CHECK(ruya_saves_write(s, &i, big, sizeof big) == 0 && ruya_saves_write(s, &i, big, sizeof big) == 0);
    CHECK(same(names(slot), "data-8 slot.json "));
    memset(&t, 0, sizeof t);
    t.on = 1;
    CHECK(ruya_saves_write(s, &i, "c", 1) == 0);
    t.on = 0;
    CHECK(t.calls < 200); /* its 16 MiB are a thousand reads */
    ruya_saves_close(plain);
    ruya_saves_close(s);
}

static void test_refused(void)
{
    static const char *const text[] = {
        "two\nlines", "a\ttab", "<b>bold", "see https://example.org", "\xe2\x80\xae" "turned", "\xff", " ",
        "zero\xe2\x80\x8bwidth", "\xee\x80\x80", "\xed\xa0\x80"};
    static const char *const slot[] = {"", ".", "..", ".x", "-x", "Slot", "a/b", "a b",
                                       "123456789012345678901234567890123", "caf\xc3\xa9"};
    static const char *const accepts[] = {"core 1", NULL};
    const ruya_saves_options bad_options = {.accepts = accepts};
    ruya_save_info i = {.kind = RUYA_SAVE, .slot = "slot1"};
    char many[200];
    ruya_saves *s, *none = (ruya_saves *)many;
    ruya_save_item *list = (ruya_save_item *)many;
    void *data = many;
    size_t len = 1;
    what = "what is refused";
    new_data();
    s = open_data();
    for (size_t n = 0; n < LEN(text); n++) {
        i.title = text[n], i.progress = NULL;
        CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
        i.title = NULL, i.progress = text[n];
        CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
    }
    memset(many, 'a', sizeof many);
    many[121] = '\0';
    CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
    i.progress = many;
    CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
    many[120] = '\0';
    CHECK(ruya_saves_write(s, &i, "x", 1) == 0);
    many[81] = '\0', i.title = many;
    CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
    many[80] = '\0';
    CHECK(ruya_saves_write(s, &i, "x", 1) == 0);
    i.title = i.progress = "";
    CHECK(ruya_saves_write(s, &i, "x", 1) == 0);
    i.compat = "core 1";
    CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
    i.compat = NULL, i.format_id = "s/ram";
    CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
    i.format_id = "sram", i.play_seconds = ((uint64_t)1 << 53) + 1;
    CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
    i.play_seconds = 0;
    CHECK(ruya_saves_write(s, &i, NULL, 1) == -EINVAL);
    CHECK(ruya_saves_write(s, &i, "x", RUYA_SAVE_MAX_BYTES + 1) == -EFBIG);
    i.kind = (ruya_save_kind)2;
    CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
    i.kind = RUYA_SAVE;
    for (size_t n = 0; n < LEN(slot); n++) {
        i.slot = slot[n];
        CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
        CHECK(same(read_text(s, RUYA_SAVE, slot[n]), strerror(EINVAL)));
        CHECK(ruya_saves_remove(s, RUYA_SAVE, slot[n]) == -EINVAL);
    }
    i.slot = NULL;
    CHECK(ruya_saves_write(s, &i, "x", 1) == -EINVAL);
    CHECK(same(names(in("%s/data/saves/main", work)), "slot1 ")); /* nothing refused left a folder */

    /* On every error the pointer is NULL. */
    CHECK(ruya_saves_read(s, RUYA_SAVE, "none", &data, &len) == -ENOENT && !data && !len);
    CHECK(ruya_saves_list(s, (ruya_save_kind)2, &list, &len) == -EINVAL && !list);
    remove_tree(in("%s/data/saves/main", work));
    put(in("%s/data/saves/main", work), "a file");
    list = (ruya_save_item *)many;
    CHECK(ruya_saves_list(s, RUYA_SAVE, &list, &len) == -EIO && !list);
    CHECK(ruya_saves_open("Upper", NULL, &none) == -EINVAL && !none);
    none = (ruya_saves *)many;
    CHECK(ruya_saves_open("a", &bad_options, &none) == -EINVAL && !none);
    none = (ruya_saves *)many;
    CHECK(ruya_saves_open_rom("abc", "snes", NULL, NULL, &none) == -EINVAL && !none);
    none = (ruya_saves *)many;
    CHECK(setenv("XDG_DATA_HOME", in("%s/nowhere", work), 1) == 0);
    CHECK(ruya_saves_open(NULL, NULL, &none) == -ENOENT && !none);
    ruya_saves_close(s);
    ruya_saves_close(NULL);
}

/* Only a folder that is not there is "no data folder": one that cannot be opened may hold saves. */
static void test_open_fails(void)
{
    static const struct { int error, answer; } on[] = {
        {ENOENT, -ENOENT}, {ENOTDIR, -ENOENT}, {EIO, -EIO}, {EACCES, -EIO}, {EPERM, -EIO}, {ELOOP, -EIO},
        {ESTALE, -EIO}, {ENOMEM, -ENOMEM}, {EMFILE, -ENOMEM}, {ENFILE, -ENOMEM}};
    static char longest[2 * PATH_MAX];
    ruya_saves *s;
    what = "a data folder that cannot be opened";
    new_data();
    CHECK(setenv("XDG_DATA_HOME", in("%s/data", work), 1) == 0);
    for (size_t n = 0; n < LEN(on); n++) {
        memset(&t, 0, sizeof t);
        t.fail_at = 1;
        t.fail_errno = on[n].error;
        t.on = 1;
        s = (ruya_saves *)longest;
        CHECK(ruya_saves_open(NULL, NULL, &s) == on[n].answer && !s);
        t.on = 0;
        CHECK(same(t.failed, "open"));
    }
    memset(longest, 'a', sizeof longest - 1);
    longest[0] = '/';
    CHECK(setenv("XDG_DATA_HOME", longest, 1) == 0 && ruya_saves_open(NULL, NULL, &s) == -EIO && !s);
}

static void test_pictures(void)
{
    static const struct { unsigned w, h; size_t len; int kept; } size[] = {
        {640, 360, 100, 1}, {1280, 720, RUYA_PICTURE_MAX_BYTES, 1}, {1281, 720, 100, 0}, {1280, 721, 100, 0},
        {0, 360, 100, 0}, {640, 360, RUYA_PICTURE_MAX_BYTES + 1, 0}, {640, 360, 20, 0}};
    ruya_save_info i = {.kind = RUYA_SAVE, .slot = "slot1"};
    ruya_save_item *list;
    ruya_saves *s;
    size_t count;
    what = "a picture";
    new_data();
    s = open_data();
    for (size_t n = 0; n < LEN(size); n++) {
        i.picture = png(size[n].w, size[n].h);
        i.picture_len = size[n].len;
        CHECK(ruya_saves_write(s, &i, "x", 1) == !size[n].kept); /* 1: saved, without its picture */
        CHECK(ruya_saves_list(s, RUYA_SAVE, &list, &count) == 0 && count == 1);
        CHECK(size[n].kept ? list[0].picture_path && there(list[0].picture_path) : !list[0].picture_path);
        ruya_saves_list_free(list, count);
    }
    i.picture = "GIF89a, not a PNG at all, but long enough to be one";
    i.picture_len = 50;
    CHECK(ruya_saves_write(s, &i, "x", 1) == 1);
    CHECK(same(names(in("%s/data/saves/main/slot1", work)), "data-7 data-8 slot.json "));
    ruya_saves_close(s);
}

static void test_list_and_limits(void)
{
    ruya_save_item *list;
    ruya_saves *s;
    size_t count = 9;
    char slot[16];
    what = "a list";
    new_data();
    s = open_data();
    CHECK(ruya_saves_list(s, RUYA_SAVE, &list, &count) == 0 && !list && !count);
    for (int n = 0; n < RUYA_SAVES_MAX_SLOTS; n++) {
        snprintf(slot, sizeof slot, "s%d", n);
        CHECK(write_text(s, slot, slot) == 0);
    }
    CHECK(write_text(s, "s100", "one too many") == -EFBIG && !there(in("%s/data/saves/main/s100", work)));
    CHECK(write_text(s, "s99", "again") == 0); /* a slot there is may be written */
    before_state(s);                           /* the states have a limit of their own */
    CHECK(symlink("s1", in("%s/data/saves/main/link", work)) == 0 &&
          mkdir(in("%s/data/saves/main/empty", work), 0700) == 0);
    put(in("%s/data/saves/main/s5/slot.json", work), "{");
    put(in("%s/data/saves/main/s6/slot.json", work),
        "{\"format\":1,\"current\":{\"n\":1,\"saved_at\":9007199254740992,\"size\":1,"
        "\"sha256\":\"0000000000000000000000000000000000000000000000000000000000000000\"}}");
    CHECK(ruya_saves_list(s, RUYA_SAVE, &list, &count) == 0 && count == RUYA_SAVES_MAX_SLOTS);
    CHECK(same(list[0].info.slot, "s6") && list[0].fits && !list[0].damaged && !list[0].info.title);
    CHECK(same(list[count - 1].info.slot, "s5") && !list[count - 1].fits && list[count - 1].damaged);
    ruya_saves_list_free(list, count);
    ruya_saves_close(s);
}

static void test_games(void) /* where each game's saves are, and what slot.json says of it */
{
    const char *sha1 = "8934c031e251c4b3089ded14842e59a816a1a843";
    const ruya_saves_options named = {.game_title = "Lanternfall"};
    ruya_saves *s;
    what = "the games of an app";
    new_data();
    CHECK(setenv("XDG_DATA_HOME", in("%s/data", work), 1) == 0);
    CHECK(ruya_saves_open("other-1.2", &named, &s) == 0 && write_text(s, "a", "a") == 0);
    ruya_saves_close(s);
    CHECK(ruya_saves_open_rom(sha1, "chip8", "Test \"1\" \\ 2", NULL, &s) == 0 && write_text(s, "a", "a") == 0);
    ruya_saves_close(s);
    CHECK(strstr(file_text(in("%s/data/saves/rom-%s/a/slot.json", work, sha1)),
                 "\"game\": { \"title\": \"Test \\\"1\\\" \\\\ 2\", \"system\": \"chip8\" }"));
    /* A ROM whose name breaks the rules has saves all the same, without the name. */
    CHECK(ruya_saves_open_rom(sha1, "chip8", "<b>", NULL, &s) == 0 && same(read_text(s, RUYA_SAVE, "a"), "0 a"));
    CHECK(write_text(s, "a", "b") == 0);
    ruya_saves_close(s);
    CHECK(same(names(in("%s/data/saves", work)), "other-1.2 rom-8934c031e251c4b3089ded14842e59a816a1a843 "));
    /* Without XDG_DATA_HOME, or with a relative one: $HOME/.local/share. */
    CHECK(system(in("mkdir -p '%s/data/home/.local/share'", work)) == 0);
    CHECK(setenv("HOME", in("%s/data/home", work), 1) == 0 && setenv("XDG_DATA_HOME", "relative", 1) == 0);
    CHECK(ruya_saves_open(NULL, NULL, &s) == 0 && write_text(s, "a", "a") == 0);
    CHECK(there(in("%s/data/home/.local/share/saves/main/a/slot.json", work)));
    ruya_saves_close(s);
}

static void test_short_writes(void)
{
    ruya_saves *s;
    what = "a file system that writes a little at a time";
    new_data();
    s = open_data();
    memset(&t, 0, sizeof t);
    t.stutter = 1;
    t.on = 1;
    CHECK(write_text(s, "slot1", "a text of more than seven bytes") == 0);
    t.on = 0;
    CHECK(same(read_text(s, RUYA_SAVE, "slot1"), "0 a text of more than seven bytes"));
    ruya_saves_close(s);
}

static void test(const char *folder)
{
    snprintf(work, sizeof work, "%s", folder);
    snprintf(save1, sizeof save1, "%s/data/saves/main/slot1", work);
    snprintf(state1, sizeof state1, "%s/data/states/main/slot1", work);
    umask(022);
    test_order();
    for (size_t i = 0; i < LEN(changes); i++) {
        what = changes[i].name;
        test_kills(&changes[i]);
        test_faults(&changes[i]);
    }
    test_numbers();
    test_damaged();
    test_newer_format();
    test_lock();
    test_two_threads();
    test_unreadable_slot();
    test_no_handles();
    test_states();
    test_refused();
    test_open_fails();
    test_pictures();
    test_list_and_limits();
    test_games();
    test_short_writes();
    puts("test-saves: ok");
}

int main(void)
{
    return in_temp_folder("ruya-saves", test);
}
