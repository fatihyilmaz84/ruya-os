/* SPDX-License-Identifier: CC0-1.0 */
/* ruya-input: see ruya-input.h. The seat is read from the controller's device node; elsewhere than on Linux it is 0. */
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE /* O_NOFOLLOW with -std=c11 */
#endif
#include "ruya-input.h"

#ifdef __linux__

#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>

#define SEATS 4

/* What the console writes on the controllers it makes for a game. ruya-inputd holds the same words:
 * sdk/tests/seats.txt is what both are tested against. */
#define PHYS "ruya-input/pad"      /* then the seat: the Xbox 360 controller, the Switch Pro */
#define UNIQ "02:52:0"             /* then the seat and ":xx:xx:xx": the DualSense, which has no phys */
#define UNIQ_LENGTH 17
#define SONY 0x054c

/* Only an event node: SDL also gives /dev/hidrawN, and a path from elsewhere could name anything. */
static int is_event_node(const char *path)
{
    static const char folder[] = "/dev/input/event";
    size_t digits;
    if (!path || strncmp(path, folder, sizeof folder - 1) != 0) return 0;
    path += sizeof folder - 1;
    digits = strspn(path, "0123456789");
    return digits >= 1 && digits <= 10 && path[digits] == '\0';
}

/* The kernel waits for the device in both calls, and gives up when a signal comes. */
static int open_node(const char *path)
{
    int fd;
    do fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
    while (fd < 0 && errno == EINTR);
    return fd;
}

static int ask(int fd, unsigned long request, void *answer)
{
    int r;
    do r = ioctl(fd, request, answer);
    while (r < 0 && errno == EINTR);
    return r;
}

/* The text's length, 0 when the device has none, -1 when it cannot be read. `text` holds zeros, and its last one is
 * never written: the kernel cuts a text that is too long without a NUL. */
#define TEXT_SIZE 64
static int read_text(int fd, unsigned long request, char text[TEXT_SIZE])
{
    if (ask(fd, request, text) < 0) return errno == ENOENT ? 0 : -1;
    return (int)strlen(text);
}

static int seat_of_digit(char digit)
{
    return digit >= '1' && digit < '1' + SEATS ? digit - '0' : 0;
}

static int seat_of_phys(const char *phys)
{
    size_t before = sizeof PHYS - 1;
    return strlen(phys) == before + 1 && memcmp(phys, PHYS, before) == 0 ? seat_of_digit(phys[before]) : 0;
}

static int seat_of_uniq(const char *uniq)
{
    size_t before = sizeof UNIQ - 1, i;
    if (strlen(uniq) != UNIQ_LENGTH || memcmp(uniq, UNIQ, before) != 0) return 0;
    for (i = before + 1; i < UNIQ_LENGTH; i++)
        if (i % 3 == 2 ? uniq[i] != ':' : !strchr("0123456789abcdef", uniq[i])) return 0;
    return seat_of_digit(uniq[before]);
}

static int seat_of(int fd)
{
    char phys[TEXT_SIZE] = "", uniq[TEXT_SIZE] = "";
    struct input_id id = {0};
    int length = read_text(fd, EVIOCGPHYS(sizeof phys - 1), phys);
    if (length != 0) return length > 0 ? seat_of_phys(phys) : 0; /* another maker's phys: its uniq is not asked */
    if (ask(fd, EVIOCGID, &id) < 0 || id.bustype != BUS_USB || id.vendor != SONY) return 0;
    return read_text(fd, EVIOCGUNIQ(sizeof uniq - 1), uniq) > 0 ? seat_of_uniq(uniq) : 0;
}

int ruya_input_seat(const char *path)
{
    struct stat st;
    int seat = 0, before = errno, fd;
    if (!is_event_node(path)) return 0;
    fd = open_node(path);
    if (fd >= 0) {
        if (fstat(fd, &st) == 0 && S_ISCHR(st.st_mode)) seat = seat_of(fd);
        close(fd);
    }
    errno = before;
    return seat;
}

#else

int ruya_input_seat(const char *path)
{
    (void)path;
    return 0;
}

#endif
