/* SPDX-License-Identifier: CC0-1.0 */
/*
 * The rule ruya_rom_materialise_set() exists for (ADR-048 A11 point 7), shown where the developer
 * mock cannot show it (the mock keeps an entry's members side by side): the members' files sit in
 * different folders, or were deleted after they were opened, as on a console, where the app sees
 * only fds. The path the helper gives resolves every file the descriptor names to that member's
 * bytes; the canonical path (realpath) does not. For a cue set, an m3u set (the conformance run's
 * three-member shape) and a gdi. Also: the path is the first member's (the descriptor), never the
 * primary's; a second call gives fresh links and keeps nothing of the first; what it refuses. Then
 * the end of a set (ruya_rom_release_set): no fd and no folder left, a file the helper did not make
 * stays, and no link is followed.
 * No bus and no service: `make test` runs it first.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include "../src/ruya-rom-set.h"
#include "../src/sha1.h"

static int g_checks, g_failed;

static void check(int ok, const char *fmt, ...)
{
    va_list ap;
    g_checks++;
    if (ok)
        return;
    g_failed++;
    fprintf(stderr, "test-rom-set: FAILED: ");
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
    fputc('\n', stderr);
}

static void die(const char *what)
{
    fprintf(stderr, "test-rom-set: %s: %s\n", what, strerror(errno));
    exit(1);
}

/* Short enough that every path below fits its buffer (TMPDIR is a short path). */
#define WORK_MAX 1024
#define DIR_MAX (WORK_MAX + 16)
static char g_work[WORK_MAX];

/* A new folder below the work folder. */
static void folder(const char *name, char *out, size_t size)
{
    snprintf(out, size, "%s/%s", g_work, name);
    if (mkdir(out, 0700) < 0)
        die(out);
}

/* Writes `text` to `dir`/`name` (0644, as the console's collection keeps its files) and returns a
 * read-only fd of it; with `unlink_after` the file is deleted once open, so only the fd reads it. */
static int file_fd(const char *dir, const char *name, const char *text, int unlink_after)
{
    char path[PATH_MAX * 2];
    int fd;
    FILE *f;
    snprintf(path, sizeof path, "%s/%s", dir, name);
    f = fopen(path, "w");
    if (!f || fputs(text, f) < 0 || fclose(f) != 0)
        die(path);
    if (chmod(path, 0644) < 0)
        die(path);
    fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        die(path);
    if (unlink_after && unlink(path) < 0)
        die(path);
    return fd;
}

static void sha1_of_text(const char *text, char hex[41])
{
    struct sha1 s;
    sha1_init(&s);
    sha1_update(&s, text, strlen(text));
    sha1_hex(&s, hex);
}

/* The SHA-1 of the file at `path`, opened by that path; 0, or the errno of the open or read. */
static int sha1_path(const char *path, char hex[41])
{
    uint64_t size;
    int fd = open(path, O_RDONLY | O_CLOEXEC), err;
    if (fd < 0)
        return errno;
    err = sha1_fd(fd, 0, hex, &size);
    close(fd);
    return err;
}

/* The whole file at `path` read into `buf` (NUL-terminated); 0 or an errno. */
static int read_path(const char *path, char *buf, size_t size)
{
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    ssize_t got;
    if (fd < 0)
        return errno;
    got = read(fd, buf, size - 1);
    close(fd);
    if (got < 0)
        return errno;
    buf[got] = '\0';
    return 0;
}

/* The names a descriptor's text gives, by its format (the app's own job; the helper never reads a
 * descriptor): a cue's FILE lines, an m3u's lines, a gdi's track lines' fifth field. */
static int descriptor_names(const char *kind, char *text, char names[][256], int max)
{
    int n = 0, line_no = 0;
    char *save = NULL, *line;
    for (line = strtok_r(text, "\n", &save); line && n < max; line = strtok_r(NULL, "\n", &save)) {
        char *p = line;
        line_no++;
        while (*p == ' ')
            p++;
        if (strcmp(kind, "cue") == 0) {
            char *q;
            if (strncmp(p, "FILE \"", 6) != 0)
                continue;
            p += 6;
            q = strchr(p, '"');
            if (!q)
                continue;
            snprintf(names[n++], 256, "%.*s", (int)(q - p), p);
        } else if (strcmp(kind, "m3u") == 0) {
            if (*p && *p != '#')
                snprintf(names[n++], 256, "%s", p);
        } else { /* gdi: the track count, then "<n> <lba> <type> <sector size> <file> <offset>" */
            int field;
            if (line_no == 1)
                continue;
            for (field = 0; field < 4 && p; field++) {
                p = strchr(p, ' ');
                while (p && *p == ' ')
                    p++;
            }
            if (!p)
                continue;
            if (*p == '"') {
                char *q = strchr(++p, '"');
                if (q)
                    snprintf(names[n++], 256, "%.*s", (int)(q - p), p);
            } else {
                snprintf(names[n++], 256, "%.*s", (int)strcspn(p, " "), p);
            }
        }
    }
    return n;
}

/* The folder of a path: everything before its last '/'. */
static void dir_of(const char *path, char *out, size_t size)
{
    const char *slash = strrchr(path, '/');
    snprintf(out, size, "%.*s", slash ? (int)(slash - path) : 0, path);
}

/*
 * One set: its members' files (with their texts) in the folders given, member 0 the descriptor of
 * `kind`, member `primary` the one whose hash is the record's. The helper's path is member 0's
 * link and reads member 0's bytes; every name the descriptor gives resolves, next to that path, to
 * its member's bytes; next to the canonical path none does.
 */
struct set_member {
    const char *dir;
    const char *name;
    const char *text;
    int unlink_after;
};

static void check_set(const char *what, const char *id, const char *kind,
                      const struct set_member *set, int n, int primary)
{
    struct ruya_rom_member members[16];
    char path[PATH_MAX], want[PATH_MAX], text[4096], names[16][256], next_to[PATH_MAX * 2];
    char got[41], member_sha1[16][41], canonical_dir[PATH_MAX];
    char *canonical;
    int i, j, err, named, resolved_canonically = 0;

    for (i = 0; i < n; i++) {
        members[i].name = set[i].name;
        members[i].fd = file_fd(set[i].dir, set[i].name, set[i].text, set[i].unlink_after);
        sha1_of_text(set[i].text, member_sha1[i]);
    }
    err = ruya_rom_materialise_set(id, members, (size_t)n, path, sizeof path);
    check(err == 0, "%s: materialise: %s", what, strerror(-err));
    snprintf(want, sizeof want, "%s/run/ruya-roms/%s/%s", g_work, id, set[0].name);
    check(strcmp(path, want) == 0, "%s: the path is %s, not the first member's link %s", what,
          path, want);

    /* The path reads the descriptor's bytes, not the primary's. */
    err = sha1_path(path, got);
    check(err == 0 && strcmp(got, member_sha1[0]) == 0, "%s: the path does not read member 0",
          what);
    check(strcmp(got, member_sha1[primary]) != 0, "%s: the path reads the primary's bytes", what);

    /* Every name the descriptor gives resolves next to the path, to that member's bytes. */
    err = read_path(path, text, sizeof text);
    check(err == 0, "%s: the descriptor does not read through the path: %s", what, strerror(err));
    named = descriptor_names(kind, text, names, 16);
    check(named == n - 1, "%s: the descriptor names %d files, the set has %d", what, named, n - 1);
    dir_of(path, next_to, sizeof next_to);
    for (j = 0; j < named; j++) {
        char by_name[PATH_MAX * 3];
        int member = -1;
        for (i = 1; i < n; i++)
            if (strcmp(set[i].name, names[j]) == 0)
                member = i;
        check(member > 0, "%s: the descriptor names %s, which is no member", what, names[j]);
        snprintf(by_name, sizeof by_name, "%s/%s", next_to, names[j]);
        err = sha1_path(by_name, got);
        check(err == 0 && member > 0 && strcmp(got, member_sha1[member]) == 0,
              "%s: %s does not resolve next to the path (%s)", what, names[j],
              err ? strerror(err) : "other bytes");
    }

    /* The canonical path resolves none of them: the files are not side by side anywhere else
     * (or the descriptor itself is gone, and realpath fails). */
    canonical = realpath(path, NULL);
    if (canonical) {
        dir_of(canonical, canonical_dir, sizeof canonical_dir);
        for (j = 0; j < named; j++) {
            char by_name[PATH_MAX * 3];
            snprintf(by_name, sizeof by_name, "%s/%s", canonical_dir, names[j]);
            if (sha1_path(by_name, got) == 0)
                resolved_canonically++;
        }
        free(canonical);
    }
    check(resolved_canonically == 0, "%s: %d names resolve next to the canonical path too: the "
          "test does not show the rule", what, resolved_canonically);

    for (i = 0; i < n; i++)
        close(members[i].fd);
}

/* The only names in the ruya-roms folder are entry ids: no fresh folder of a call is left. */
static void check_no_leftover(const char *what)
{
    char roms[PATH_MAX];
    DIR *d;
    struct dirent *e;
    snprintf(roms, sizeof roms, "%s/run/ruya-roms", g_work);
    d = opendir(roms);
    check(d != NULL, "%s: no ruya-roms folder", what);
    if (!d)
        return;
    while ((e = readdir(d)) != NULL)
        check(strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0 || e->d_name[0] != '.',
              "%s: %s is left in ruya-roms", what, e->d_name);
    closedir(d);
}

static int fd_is_closed(int fd)
{
    return fcntl(fd, F_GETFD) < 0 && errno == EBADF;
}

static int exists(const char *path)
{
    struct stat st;
    return lstat(path, &st) == 0;
}

/* A set of a cue and one track, from new fds of the files in `dir`. */
static void open_pair(const char *dir, struct ruya_rom_member pair[2])
{
    pair[0].name = "Game.cue";
    pair[0].fd = file_fd(dir, "pair.cue", "FILE \"Game.bin\" BINARY\n", 0);
    pair[1].name = "Game.bin";
    pair[1].fd = file_fd(dir, "pair.bin", "data", 0);
}

/* ruya_rom_release_set(): `run` is XDG_RUNTIME_DIR, `dir` a folder that is nobody's ruya-roms. */
static void check_release(const char *run, const char *dir, const char *id)
{
    struct ruya_rom_member pair[2];
    char path[PATH_MAX], at[PATH_MAX * 2], inside[PATH_MAX * 2], text[64];
    char roms[DIR_MAX + 16], folder_of[DIR_MAX + 64], target[DIR_MAX + 16], moved[DIR_MAX + 16];
    struct dirent *e;
    DIR *d;
    /* Links that are not the helper's, two of them nearly: another folder's number, no number. */
    static const char *const own_links[][2] = {
        {"shortcut", "/etc/hostname"}, {"other-folder", "/proc/self/xx/7"}, {"no-number", "/proc/self/fd/x"}};
    int a, b, err, kept = 0;

    snprintf(roms, sizeof roms, "%s/ruya-roms", run);
    snprintf(folder_of, sizeof folder_of, "%s/%s", roms, id);
    close(file_fd(dir, "target", "not ours", 0));
    snprintf(target, sizeof target, "%s/target", dir);

    /* Its own set: both fds closed, the folder gone; again is fine. */
    open_pair(dir, pair);
    a = pair[0].fd;
    b = pair[1].fd;
    err = ruya_rom_materialise_set(id, pair, 2, path, sizeof path);
    check(err == 0, "release: materialise: %s", strerror(-err));
    err = ruya_rom_release_set(id, pair, 2);
    check(err == 0, "release: %s", strerror(-err));
    check(fd_is_closed(a) && fd_is_closed(b), "release: an fd is left open");
    check(pair[0].fd == -1 && pair[1].fd == -1, "release: a closed fd is still in the set");
    check(!exists(folder_of), "release: the folder is left");
    check(ruya_rom_release_set(id, pair, 2) == 0, "release: a second time fails");
    check_no_leftover("after a release");

    /* What the helper did not make stays: a file, a link of its own, and a link in the place of
     * a member; no link's target is touched. */
    open_pair(dir, pair);
    check(ruya_rom_materialise_set(id, pair, 2, path, sizeof path) == 0, "foreign: materialise");
    close(file_fd(folder_of, "Game.srm", "a save", 0));
    for (b = 0; b < (int)(sizeof own_links / sizeof own_links[0]); b++) {
        snprintf(at, sizeof at, "%s/%s", folder_of, own_links[b][0]);
        if (symlink(own_links[b][1], at) < 0)
            die(at);
    }
    snprintf(at, sizeof at, "%s/Game.bin", folder_of);
    if (unlink(at) < 0 || symlink(target, at) < 0)
        die(at);
    a = pair[0].fd;
    err = ruya_rom_release_set(id, pair, 2);
    check(err == -ENOTEMPTY, "foreign: release answers %d, not -ENOTEMPTY", err);
    check(fd_is_closed(a), "foreign: an fd is left open");
    snprintf(inside, sizeof inside, "%s/Game.cue", folder_of);
    check(!exists(inside), "foreign: the helper's own link is left");
    snprintf(inside, sizeof inside, "%s/Game.srm", folder_of);
    check(read_path(inside, text, sizeof text) == 0 && strcmp(text, "a save") == 0,
          "foreign: the file is not left as it was");
    check(exists(at), "foreign: the link in a member's place is removed");
    for (b = 0; b < (int)(sizeof own_links / sizeof own_links[0]); b++) {
        snprintf(inside, sizeof inside, "%s/%s", folder_of, own_links[b][0]);
        check(exists(inside), "foreign: the link %s is removed", own_links[b][0]);
    }
    check(read_path(target, text, sizeof text) == 0 && strcmp(text, "not ours") == 0,
          "foreign: a link's target is touched");

    /* The next materialise moves that folder aside and keeps what is not its own. */
    open_pair(dir, pair);
    check(ruya_rom_materialise_set(id, pair, 2, path, sizeof path) == 0, "aside: materialise");
    d = opendir(roms);
    if (!d)
        die(roms);
    while ((e = readdir(d)) != NULL) {
        if (e->d_name[0] != '.' || strlen(e->d_name) < 3)
            continue;
        snprintf(inside, sizeof inside, "%s/%s/Game.srm", roms, e->d_name);
        kept += exists(inside);
    }
    closedir(d);
    check(kept == 1, "aside: the file is in %d folders, not 1", kept);
    check(ruya_rom_release_set(id, pair, 2) == 0, "aside: release of the new folder");

    /* The entry's folder is a link to a folder that holds a link like the helper's: not followed. */
    snprintf(moved, sizeof moved, "%s/elsewhere", dir);
    if (mkdir(moved, 0700) < 0)
        die(moved);
    snprintf(inside, sizeof inside, "%s/Game.cue", moved);
    if (symlink("/proc/self/fd/0", inside) < 0 || symlink(moved, folder_of) < 0)
        die(inside);
    open_pair(dir, pair);
    a = pair[0].fd;
    err = ruya_rom_release_set(id, pair, 2);
    check(err == -ENOTDIR, "linked folder: release answers %d, not -ENOTDIR", err);
    check(fd_is_closed(a), "linked folder: an fd is left open");
    check(exists(folder_of) && exists(inside), "linked folder: the link or its target is changed");

    /* ruya-roms itself is a link: not followed either. */
    if (unlink(folder_of) < 0)
        die(folder_of);
    snprintf(moved, sizeof moved, "%s/roms-moved", dir);
    if (rename(roms, moved) < 0 || symlink(moved, roms) < 0)
        die(moved);
    open_pair(dir, pair);
    check(ruya_rom_materialise_set(id, pair, 2, path, sizeof path) == -ENOTDIR,
          "linked ruya-roms: materialise is not refused");
    snprintf(at, sizeof at, "%s/%s", moved, id);
    if (mkdir(at, 0700) < 0)
        die(at);
    err = ruya_rom_release_set(id, pair, 2);
    check(err == -ENOTDIR, "linked ruya-roms: release answers %d, not -ENOTDIR", err);
    check(exists(at), "linked ruya-roms: a folder behind the link is removed");
    if (unlink(roms) < 0)
        die(roms);

    /* Also with a bad entry id the fds are closed; with no ruya-roms there is nothing to remove. */
    open_pair(dir, pair);
    a = pair[0].fd;
    check(ruya_rom_release_set("../x", pair, 2) == -EINVAL, "a bad entry id is not refused");
    check(fd_is_closed(a), "a bad entry id leaves an fd open");
    check(ruya_rom_release_set(id, NULL, 0) == 0, "no ruya-roms: release fails");
}

/* A link the release cannot remove (its folder is not writable): that error, not -ENOTEMPTY. Run
 * in a child that is not root, since root writes anywhere. */
static void check_unwritable(const char *id)
{
    char run[DIR_MAX], at[DIR_MAX + 64], path[PATH_MAX];
    struct ruya_rom_member pair[2];
    int status = 0, err, a;
    pid_t child;

    folder("unwritable", run, sizeof run);
    if (geteuid() == 0 && (chmod(g_work, 0711) < 0 || chown(run, 65534, 65534) < 0))
        die(run);
    child = fork();
    if (child < 0)
        die("fork");
    if (child == 0) {
        if (geteuid() == 0 && (setgid(65534) < 0 || setuid(65534) < 0))
            die("setuid");
        g_failed = 0;
        setenv("XDG_RUNTIME_DIR", run, 1);
        open_pair(run, pair);
        a = pair[0].fd;
        check(ruya_rom_materialise_set(id, pair, 2, path, sizeof path) == 0,
              "unwritable: materialise");
        snprintf(at, sizeof at, "%s/ruya-roms/%s", run, id);
        if (chmod(at, 0500) < 0)
            die(at);
        err = ruya_rom_release_set(id, pair, 2);
        check(err == -EACCES, "unwritable: release answers %d, not -EACCES", err);
        check(fd_is_closed(a), "unwritable: an fd is left open");
        if (chmod(at, 0700) < 0)
            die(at);
        check(ruya_rom_release_set(id, pair, 2) == 0, "unwritable: release once writable");
        _exit(g_failed ? 1 : 0);
    }
    if (waitpid(child, &status, 0) != child)
        die("waitpid");
    check(WIFEXITED(status) && WEXITSTATUS(status) == 0, "unwritable: the checks of the child");
}

#define CUE_ID "0123456789abcdef0123456789abcdef"
#define M3U_ID "00112233445566778899aabbccddeeff"
#define GDI_ID "fedcba9876543210fedcba9876543210"

int main(void)
{
    const char *tmp = getenv("TMPDIR");
    char a[DIR_MAX], b[DIR_MAX], c[DIR_MAX], d[DIR_MAX], run[DIR_MAX];
    char path[PATH_MAX], link[PATH_MAX], at[PATH_MAX * 2], want[64];
    struct ruya_rom_member again[2], bad[RUYA_ROM_MAX_MEMBERS + 1];
    struct stat st;
    ssize_t len;
    int i, err, fd;

    snprintf(g_work, sizeof g_work, "%s/rom-set-XXXXXX", tmp && *tmp ? tmp : "/tmp");
    if (!mkdtemp(g_work))
        die("mkdtemp");
    folder("a", a, sizeof a);
    folder("b", b, sizeof b);
    folder("c", c, sizeof c);
    folder("d", d, sizeof d);
    folder("run", run, sizeof run);
    setenv("XDG_RUNTIME_DIR", run, 1);

    /* A cue and its two tracks, each in a folder of its own. */
    {
        const struct set_member cue[] = {
            {a, "Game.cue",
             "FILE \"Game (Track 1).bin\" BINARY\n  TRACK 01 MODE2/2352\n    INDEX 01 00:00:00\n"
             "FILE \"Game (Track 2).bin\" BINARY\n  TRACK 02 AUDIO\n    INDEX 01 00:00:00\n",
             0},
            {b, "Game (Track 1).bin", "data track", 0},
            {c, "Game (Track 2).bin", "audio track", 0},
        };
        check_set("cue", CUE_ID, "cue", cue, 3, 1);
    }
    /* The conformance run's m3u set: the playlist, then its two discs, deleted once open. */
    {
        const struct set_member m3u[] = {
            {a, "Mock Disc.m3u", "Mock Disc (Disc 1).bin\nMock Disc (Disc 2).bin\n", 0},
            {d, "Mock Disc (Disc 1).bin", "disc one", 1},
            {d, "Mock Disc (Disc 2).bin", "disc two", 1},
        };
        check_set("m3u", M3U_ID, "m3u", m3u, 3, 1);
    }
    /* A gdi and three tracks, one name quoted, the descriptor deleted once open. */
    {
        const struct set_member gdi[] = {
            {c, "Game.gdi",
             "3\n1 0 4 2352 track01.bin 0\n2 756 0 2352 \"track 02.raw\" 0\n"
             "3 45000 4 2352 track03.bin 0\n",
             1},
            {a, "track01.bin", "gdi data", 0},
            {b, "track 02.raw", "gdi audio", 0},
            {d, "track03.bin", "gdi data two", 0},
        };
        check_set("gdi", GDI_ID, "gdi", gdi, 4, 1);
    }
    check_no_leftover("after three sets");

    /* The folders are the app's alone. */
    snprintf(at, sizeof at, "%s/ruya-roms", run);
    check(lstat(at, &st) == 0 && S_ISDIR(st.st_mode) && (st.st_mode & 0777) == 0700,
          "ruya-roms is not a 0700 folder");
    snprintf(at, sizeof at, "%s/ruya-roms/%s", run, CUE_ID);
    check(lstat(at, &st) == 0 && S_ISDIR(st.st_mode) && (st.st_mode & 0777) == 0700,
          "the entry's folder is not a 0700 folder");

    /* A second call: fresh links to the new fds, and nothing of the first call left. */
    again[0].name = "Game.cue";
    again[0].fd = file_fd(b, "again.cue", "FILE \"Game (Track 1).bin\" BINARY\n", 0);
    again[1].name = "Game (Track 1).bin";
    again[1].fd = file_fd(c, "again.bin", "data track", 0);
    err = ruya_rom_materialise_set(CUE_ID, again, 2, path, sizeof path);
    check(err == 0, "again: %s", strerror(-err));
    len = readlink(path, link, sizeof link - 1);
    check(len > 0, "again: the path is no link");
    if (len > 0)
        link[len] = '\0';
    snprintf(want, sizeof want, "/proc/self/fd/%d", again[0].fd);
    check(len > 0 && strcmp(link, want) == 0, "again: the link is %s, not %s", len > 0 ? link : "",
          want);
    snprintf(at, sizeof at, "%s/ruya-roms/%s/Game (Track 2).bin", run, CUE_ID);
    check(lstat(at, &st) < 0 && errno == ENOENT, "again: the first call's Track 2 link is left");
    check_no_leftover("after a second call");

    /* Refused, and the folder of the call before stays as it was. */
    for (i = 0; i <= RUYA_ROM_MAX_MEMBERS; i++) {
        static char names[RUYA_ROM_MAX_MEMBERS + 1][24];
        snprintf(names[i], sizeof names[i], "t%d.bin", i);
        bad[i].name = names[i];
        bad[i].fd = again[1].fd;
    }
    check(ruya_rom_materialise_set(CUE_ID, bad, RUYA_ROM_MAX_MEMBERS + 1, path, sizeof path) ==
              -EINVAL, "129 members are not refused");
    check(ruya_rom_materialise_set(CUE_ID, bad, 0, path, sizeof path) == -EINVAL,
          "no member is not refused");
    {
        const char *names[] = {"", ".", "..", "../up.bin", "a/b.bin", "/etc/passwd"};
        for (i = 0; i < (int)(sizeof names / sizeof names[0]); i++) {
            struct ruya_rom_member one = {names[i], again[1].fd};
            check(ruya_rom_materialise_set(CUE_ID, &one, 1, path, sizeof path) == -EINVAL,
                  "the name \"%s\" is not refused", names[i]);
            check(path[0] == '\0', "a refusal leaves a path");
        }
    }
    {
        struct ruya_rom_member twice[2] = {{"Game.cue", again[0].fd}, {"Game.cue", again[1].fd}};
        check(ruya_rom_materialise_set(CUE_ID, twice, 2, path, sizeof path) == -EINVAL,
              "a name twice is not refused");
    }
    {
        const char *ids[] = {"0123456789ABCDEF0123456789ABCDEF", "0123", "../x", "",
                             "0123456789abcdef0123456789abcdef0"};
        for (i = 0; i < (int)(sizeof ids / sizeof ids[0]); i++)
            check(ruya_rom_materialise_set(ids[i], again, 2, path, sizeof path) == -EINVAL,
                  "the entry id \"%s\" is not refused", ids[i]);
    }
    fd = dup(again[1].fd);
    close(fd);
    {
        struct ruya_rom_member closed = {"x.bin", fd};
        check(ruya_rom_materialise_set(CUE_ID, &closed, 1, path, sizeof path) == -EBADF,
              "a closed fd is not refused");
    }
    check(ruya_rom_materialise_set(CUE_ID, again, 2, path, 8) == -ENAMETOOLONG,
          "a short path buffer is not refused");
    unsetenv("XDG_RUNTIME_DIR");
    check(ruya_rom_materialise_set(CUE_ID, again, 2, path, sizeof path) == -ENOENT,
          "no XDG_RUNTIME_DIR is not refused");
    setenv("XDG_RUNTIME_DIR", run, 1);
    snprintf(at, sizeof at, "%s/ruya-roms/%s/Game.cue", run, CUE_ID);
    len = readlink(at, link, sizeof link - 1);
    if (len > 0)
        link[len] = '\0';
    check(len > 0 && strcmp(link, want) == 0, "a refusal changed the folder of the call before");
    check_no_leftover("after the refusals");

    close(again[0].fd);
    close(again[1].fd);
    check_release(run, d, GDI_ID);
    check_unwritable(GDI_ID);
    {
        char cmd[WORK_MAX + 16];
        snprintf(cmd, sizeof cmd, "rm -rf '%s'", g_work);
        if (system(cmd) != 0)
            fprintf(stderr, "test-rom-set: could not remove %s\n", g_work);
    }
    if (g_failed) {
        fprintf(stderr, "test-rom-set: %d of %d checks FAILED\n", g_failed, g_checks);
        return 1;
    }
    printf("test-rom-set: ok (%d checks)\n", g_checks);
    return 0;
}
