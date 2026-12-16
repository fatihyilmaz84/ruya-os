#pragma once

#include <QByteArray>
#include <QString>
#include <QStringList>

#include <functional>
#include <vector>

// The system calls PadDevices makes, in one place (RUY-1788): the platform's (PadDevices.cpp, Linux: the
// /dev/input folder, open(2), the evdev ioctls, read(2), a QSocketNotifier per node and a QFileSystemWatcher)
// or a test's, which plays nodes, their phys, their permissions and their events on any host
// (shell/kit/tests/FakePadIo.h). Nothing here grabs a node or writes to one: there is no call for it. A plain
// interface, header-only, so a test can hand its own to the app host's library (PadKeys) across the library's
// boundary. Kit-private C++ (RuyaKitPads), not RuyaKit's API.
class PadIo
{
public:
    // The kernel's open(2) flags (asm-generic/fcntl.h; PadDevices.cpp checks them against <fcntl.h>), so the
    // flags PadDevices asks for are the same numbers on every host and a test can pin them.
    static constexpr int OpenReadOnly = 0;
    static constexpr int OpenAccessMask = 3;   // O_ACCMODE: O_WRONLY 1, O_RDWR 2
    static constexpr int OpenNonBlock = 04000;
    static constexpr int OpenCloseOnExec = 02000000;

    struct Event
    {
        int type;
        int code;
        int value;
    };
    struct AbsInfo
    {
        int value;
        int minimum;
        int maximum;
    };

    virtual ~PadIo() = default;

    // The event nodes in `dir`, as paths (`<dir>/event*`), in no particular order.
    virtual QStringList nodes(const QString &dir) = 0;
    // A descriptor (>= 0), or -errno (EACCES before the node's ACL is set, ENOENT when it went away).
    virtual int open(const QString &path, int flags) = 0;
    // EVIOCGPHYS: the device's phys ("ruya-input/pad1", "usb-0000:00:14.0-2/input0"), "" when it has none.
    virtual QByteArray phys(int fd) = 0;
    // EVIOCGABS of `code`; false when the device has no such axis.
    virtual bool absInfo(int fd, int code, AbsInfo *info) = 0;
    // EVIOCGKEY: the bitmap of the keys down now, one bit per key code; empty when it failed.
    virtual QByteArray keyBits(int fd) = 0;
    // The events waiting on the node, at most `max`, appended to `out`: their count, 0 at the end of the
    // file, or -errno (EAGAIN: none waiting; ENODEV: the device is gone).
    virtual int read(int fd, std::vector<Event> &out, int max) = 0;
    virtual void close(int fd) = 0;
    // Calls `ready` (later, from the event loop) while `fd` has events waiting, until unwatch(fd).
    virtual void watch(int fd, std::function<void()> ready) = 0;
    virtual void unwatch(int fd) = 0;
    // Calls `changed` (later, from the event loop) at every change of `dir` itself or of a node in it
    // (created, removed, its attributes such as an ACL set: inotify's IN_CREATE, IN_DELETE and IN_ATTRIB,
    // which QFileSystemWatcher asks for on a folder), until unwatchDirectory(). False when it cannot watch.
    virtual bool watchDirectory(const QString &dir, std::function<void()> changed) = 0;
    virtual void unwatchDirectory(const QString &dir) = 0;
    // udev's database says the node is a joystick (ID_INPUT_JOYSTICK=1, /run/udev/data): the shell's mode only.
    virtual bool isJoystick(const QString &path) = 0;
};
