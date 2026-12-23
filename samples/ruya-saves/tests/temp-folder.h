/* SPDX-License-Identifier: CC0-1.0 */
/*
 * Runs a test in a process of its own with a new temporary folder, and removes the folder however that
 * process ends: done, a failed check, an abort, a crash, or Ctrl-C and SIGTERM on the whole test.
 * Needs _GNU_SOURCE.
 */
#include <errno.h>
#include <ftw.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static pid_t temp_test;

static void temp_stop(int sig)
{
    (void)sig;
    kill(-temp_test, SIGKILL); /* the test and what it started */
}

static int temp_remove(const char *path, const struct stat *st, int type, struct FTW *ftw)
{
    (void)st, (void)type, (void)ftw;
    return remove(path);
}

/* What main returns: 0 when the test returned, else 1. */
static int in_temp_folder(const char *name, void (*test)(const char *folder))
{
    const struct sigaction stop = {.sa_handler = temp_stop};
    const char *tmp = getenv("TMPDIR");
    char folder[PATH_MAX - 512];
    int status = 1;
    snprintf(folder, sizeof folder, "%s/%s-XXXXXX", tmp && *tmp ? tmp : "/tmp", name);
    if (!mkdtemp(folder)) {
        perror(folder);
        return 1;
    }
    fflush(NULL);
    temp_test = fork();
    if (temp_test == 0) {
        setpgid(0, 0);
        test(folder);
        exit(0);
    }
    if (temp_test > 0) {
        setpgid(temp_test, temp_test);
        sigaction(SIGINT, &stop, NULL);
        sigaction(SIGTERM, &stop, NULL);
        sigaction(SIGHUP, &stop, NULL);
        while (waitpid(temp_test, &status, 0) < 0 && errno == EINTR)
            ;
        kill(-temp_test, SIGKILL); /* a process of it that is left */
    }
    if (nftw(folder, temp_remove, 16, FTW_DEPTH | FTW_PHYS) != 0) {
        perror(folder);
        return 1;
    }
    return status != 0;
}
