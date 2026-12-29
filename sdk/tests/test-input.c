/* SPDX-License-Identifier: CC0-1.0 */
/* ruya_input_seat on devices of the test's own: every system call of ruya-input.c is replaced here (the Makefile
 * links it with --wrap), and ioctl answers as the kernel's evdev does.
 *
 *     test-input seats.txt      the words that the console writes, with the seat of each
 *
 * On Windows there is nothing to replace: every path gives 0. */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ruya-input.h"

static int failed;
static const char *what = ""; /* the case that runs, for a failure's message */
#define CHECK(condition)                                                                                               \
    do {                                                                                                               \
        if (!(condition)) {                                                                                            \
            failed++;                                                                                                  \
            fprintf(stderr, "test-input: line %d: %s (%s)\n", __LINE__, #condition, what);                             \
        }                                                                                                              \
    } while (0)

/* The seat for `path`, and that the call left errno alone. */
static int seat_at(const char *path)
{
    int seat;
    errno = 4321;
    seat = ruya_input_seat(path);
    CHECK(errno == 4321);
    return seat;
}

#ifdef _WIN32

int main(void)
{
    CHECK(seat_at(NULL) == 0);
    CHECK(seat_at("") == 0);
    CHECK(seat_at("/dev/input/event7") == 0);
    CHECK(seat_at("\\\\?\\HID#VID_045E&PID_028E") == 0);
    printf("test-input: %s\n", failed ? "FAILED" : "ok");
    return failed != 0;
}

#else

#include <fcntl.h>
#include <linux/input.h>
#include <stdarg.h>
#include <sys/ioctl.h>
#include <sys/stat.h>

/* --- The device ------------------------------------------------------------------------------ */

#define NODE "/dev/input/event7"
#define FD 77

static struct {
    mode_t type;
    const char *phys, *uniq; /* NULL: the device has none */
    unsigned bus, vendor;
    int open_errno, stat_errno, phys_errno, id_errno, uniq_errno; /* that call fails with it */
    int signals;             /* 1: each open and ioctl is interrupted once before it works */
} device;

static struct {
    int opens, fds; /* tries to open, and what is open now */
    int uniqs;      /* times the uniq was asked */
    int interrupted; /* the last call was */
} seen;

static void plug(const char *phys, const char *uniq, unsigned bus, unsigned vendor)
{
    memset(&device, 0, sizeof device);
    memset(&seen, 0, sizeof seen);
    device.type = S_IFCHR;
    device.phys = phys;
    device.uniq = uniq;
    device.bus = bus;
    device.vendor = vendor;
}

static int fails(int with)
{
    seen.interrupted = device.signals && !seen.interrupted;
    if (seen.interrupted) with = EINTR;
    if (with) errno = with;
    return with != 0;
}

int __wrap_open(const char *path, int flags, ...)
{
    CHECK(strcmp(path, NODE) == 0);
    /* Never to write, never waiting for a FIFO's writer, never through a link, never left to a child. */
    CHECK(flags == (O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW));
    seen.opens++;
    if (fails(device.open_errno)) return -1;
    seen.fds++;
    return FD;
}

int __wrap_close(int fd)
{
    CHECK(fd == FD);
    seen.fds--;
    errno = EIO; /* a close may set it */
    return 0;
}

int __wrap_fstat(int fd, struct stat *st)
{
    CHECK(fd == FD);
    if (device.stat_errno) {
        errno = device.stat_errno;
        return -1;
    }
    memset(st, 0, sizeof *st);
    st->st_mode = device.type | 0600;
    return 0;
}

/* As str_to_user in drivers/input/evdev.c: with its NUL when there is room, else cut without one. */
static int text_to_user(const char *text, void *to, size_t size)
{
    size_t length;
    if (!text) {
        errno = ENOENT;
        return -1;
    }
    length = strlen(text) + 1;
    if (length > size) length = size;
    memcpy(to, text, length);
    return (int)length;
}

int __wrap_ioctl(int fd, unsigned long request, ...)
{
    va_list ap;
    void *to;
    va_start(ap, request);
    to = va_arg(ap, void *);
    va_end(ap);
    CHECK(fd == FD);
    CHECK(S_ISCHR(device.type)); /* nothing else is ever asked */
    if (request == EVIOCGID) {
        struct input_id id = {(unsigned short)device.bus, (unsigned short)device.vendor, 0x0ce6, 0x8111};
        if (fails(device.id_errno)) return -1;
        memcpy(to, &id, sizeof id);
        return 0;
    }
    if (request == EVIOCGPHYS(_IOC_SIZE(request)))
        return fails(device.phys_errno) ? -1 : text_to_user(device.phys, to, _IOC_SIZE(request));
    CHECK(request == EVIOCGUNIQ(_IOC_SIZE(request)));
    seen.uniqs++;
    return fails(device.uniq_errno) ? -1 : text_to_user(device.uniq, to, _IOC_SIZE(request));
}

/* The seat of the device that is plugged in; the call must open it once (again after a signal) and leave nothing open. */
static int seat(void)
{
    int is = seat_at(NODE);
    CHECK(seen.opens == 1 + device.signals && seen.fds == 0);
    return is;
}

/* --- The cases ------------------------------------------------------------------------------- */

#define USB 0x0003
#define BLUETOOTH 0x0005
#define SONY 0x054c
#define MICROSOFT 0x045e

static void the_words_of_the_console(const char *file)
{
    char line[256], kind[8], text[64];
    int want, lines = 0, of_seat[5] = {0};
    unsigned bus, vendor;
    FILE *f = fopen(file, "r");
    if (!f) {
        perror(file);
        exit(1);
    }
    while (fgets(line, sizeof line, f)) {
        what = line;
        if (line[0] == '#') continue;
        lines++;
        if (sscanf(line, "%d %7s %63s", &want, kind, text) == 3 && strcmp(kind, "phys") == 0)
            plug(text, NULL, USB, MICROSOFT);
        else if (sscanf(line, "%d uniq %x:%x %63s", &want, &bus, &vendor, text) == 4)
            plug(NULL, text, bus, vendor);
        else
            want = -1;
        CHECK(want >= 1 && want <= 4);
        if (want < 1 || want > 4) continue;
        of_seat[want]++;
        CHECK(seat() == want);
    }
    fclose(f);
    what = file;
    CHECK(lines == 12 && of_seat[1] == 3 && of_seat[2] == 3 && of_seat[3] == 3 && of_seat[4] == 3);
}

static void no_seat_in_the_phys(void)
{
    static const char *const others[] = {
        "ruya-input/pad", "ruya-input/pad0", "ruya-input/pad5", "ruya-input/pad9", "ruya-input/pad11",
        "ruya-input/pad1x", "ruya-input/pad1 ", " ruya-input/pad1", "ruya-input/pad/1", "ruya-input/pad\xb1",
        "Ruya-Input/Pad1", "RUYA-INPUT/PAD1", "ruya-input/kbm1", "ruya-input", "r",
        "usb-0000:00:14.0-2/input0",
        /* 62, 63, 64 and more characters: at the edge of the buffer and cut by it */
        "ruya-input/pad1xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
        "ruya-input/pad1xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
        "ruya-input/pad1xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
        "ruya-input/pad1xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
    };
    size_t i;
    for (i = 0; i < sizeof others / sizeof *others; i++) {
        what = others[i];
        /* With the uniq of a seat beside it: a device that says where it hangs is not the console's DualSense. */
        plug(others[i], "02:52:01:00:00:01", USB, SONY);
        CHECK(seat() == 0);
        CHECK(seen.uniqs == 0);
    }
    what = "an empty phys is none";
    plug("", "02:52:03:00:00:01", USB, SONY);
    CHECK(seat() == 3);
}

static void no_seat_in_the_uniq(void)
{
    static const char *const others[] = {
        "02:52:00:00:00:01", "02:52:05:00:00:01", "02:52:0a:00:00:01", "02:52:11:00:00:01", "02:52:ff:00:00:01",
        "02:53:01:00:00:01", "12:52:01:00:00:01", "02:52:01:00:00:0", "02:52:01:00:00:011", "02:52:01:00:00:01 ",
        "02:52:01:00:00:AB", "02:52:01:00:00:0g", "02:52:01:00:00-01", "02-52-01-00-00-01", "02:52:01:::::::::",
        "02:52:01", "", "a0:5a:5c:12:34:56",
        "02:52:01:00:00:01xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
    };
    size_t i;
    for (i = 0; i < sizeof others / sizeof *others; i++) {
        what = others[i];
        plug(NULL, others[i], USB, SONY);
        CHECK(seat() == 0);
        CHECK(seen.uniqs == 1);
    }
    what = "no uniq";
    plug(NULL, NULL, USB, SONY);
    CHECK(seat() == 0);
    what = "a pad over Bluetooth: its uniq is its own address";
    plug(NULL, "02:52:01:00:00:01", BLUETOOTH, SONY);
    CHECK(seat() == 0);
    what = "another vendor";
    plug(NULL, "02:52:01:00:00:01", USB, MICROSOFT);
    CHECK(seat() == 0);
}

static void other_paths(void)
{
    static const char *const others[] = {
        "", "/", "event7", "/dev/input/event", "/dev/input/event7x", "/dev/input/event7/", "/dev/input/event 7",
        "/dev/input/event-7", "/dev/input/event+7", "/dev/input/event12345678901", "/dev/input/js0", "/dev/input/mouse0",
        "/dev/hidraw0", "/dev/uinput", "/dev/input/../input/event7", "/dev/input//event7", "/dev/input/./event7",
        "/dev/input/by-id/usb-pad-event-joystick", "/DEV/INPUT/EVENT7", " /dev/input/event7", "/dev/input/event7\n",
        "/tmp/dev/input/event7", "/dev/input/event\xd9\xa7",
    };
    size_t i;
    plug("ruya-input/pad1", NULL, USB, MICROSOFT);
    what = "NULL";
    CHECK(seat_at(NULL) == 0);
    for (i = 0; i < sizeof others / sizeof *others; i++) {
        what = others[i];
        CHECK(seat_at(others[i]) == 0);
    }
    what = "no other path is opened";
    CHECK(seen.opens == 0);
}

static void no_device_there(void)
{
    static const mode_t types[] = {S_IFIFO, S_IFREG, S_IFBLK, S_IFDIR, S_IFSOCK};
    size_t i;
    what = "not a character device";
    for (i = 0; i < sizeof types / sizeof *types; i++) {
        plug("ruya-input/pad1", NULL, USB, MICROSOFT);
        device.type = types[i];
        CHECK(seat() == 0); /* and the ioctl wrapper fails when it is asked */
    }
    what = "a call fails";
    for (i = 0; i < 6; i++) {
        /* ENODEV: the controller went between the event and the call. ELOOP: a link stands there. */
        plug(i < 3 ? "ruya-input/pad1" : NULL, "02:52:01:00:00:01", USB, SONY);
        if (i == 0) device.open_errno = ELOOP;
        if (i == 1) device.stat_errno = EIO;
        if (i == 2) device.phys_errno = ENODEV;
        if (i == 3) device.phys_errno = ENODEV; /* not "no phys": the uniq is not asked */
        if (i == 4) device.id_errno = ENODEV;
        if (i == 5) device.uniq_errno = ENODEV;
        CHECK(seat() == 0);
        CHECK(i == 5 || seen.uniqs == 0);
    }
    what = "signals";
    plug("ruya-input/pad2", NULL, USB, MICROSOFT);
    device.signals = 1;
    CHECK(seat() == 2);
    plug(NULL, "02:52:04:00:00:01", USB, SONY);
    device.signals = 1;
    CHECK(seat() == 4);
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fprintf(stderr, "usage: test-input seats.txt\n");
        return 2;
    }
    the_words_of_the_console(argv[1]);
    no_seat_in_the_phys();
    no_seat_in_the_uniq();
    other_paths();
    no_device_there();
    printf("test-input: %s\n", failed ? "FAILED" : "ok");
    return failed != 0;
}

#endif
