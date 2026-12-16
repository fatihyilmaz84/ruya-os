#include "PadDevices.h"

#include "PadMapper.h"

#include <algorithm>
#include <cerrno>
#include <memory>

#ifdef Q_OS_LINUX
#include <QDir>
#include <QFile>
#include <QFileSystemWatcher>
#include <QSocketNotifier>

#include <cstring>
#include <fcntl.h>
#include <linux/input.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unistd.h>
#endif

namespace {
// The kernel's numbers (linux/input-event-codes.h), free of its headers as PadMapper's.
constexpr int EvSyn = 0x00;
constexpr int SynReport = 0;
constexpr int SynDropped = 3;
// The events one read takes at most.
constexpr int ReadBatch = 64;

bool testBit(const QByteArray &bits, int code)
{
    return code / 8 < bits.size() && (static_cast<unsigned char>(bits.at(code / 8)) >> (code % 8)) & 1;
}

#ifdef Q_OS_LINUX
static_assert(PadIo::OpenReadOnly == O_RDONLY && PadIo::OpenAccessMask == O_ACCMODE
                  && PadIo::OpenNonBlock == O_NONBLOCK && PadIo::OpenCloseOnExec == O_CLOEXEC,
              "PadIo's open flags are the kernel's");
static_assert(EvSyn == EV_SYN && SynReport == SYN_REPORT && SynDropped == SYN_DROPPED, "the kernel's event codes");

// The platform's system calls (PadIo.h).
class PosixPadIo : public PadIo
{
public:
    QStringList nodes(const QString &dir) override
    {
        const QDir folder(dir);
        QStringList paths;
        for (const QString &node :
             folder.entryList({ QStringLiteral("event*") }, QDir::System | QDir::Files | QDir::NoDotAndDotDot))
            paths.append(folder.filePath(node));
        return paths;
    }

    int open(const QString &path, int flags) override
    {
        const int fd = ::open(QFile::encodeName(path).constData(), flags);
        return fd >= 0 ? fd : -errno;
    }

    QByteArray phys(int fd) override
    {
        char phys[256] = {};
        if (::ioctl(fd, EVIOCGPHYS(sizeof(phys) - 1), phys) < 0)
            return QByteArray();
        return QByteArray(phys);
    }

    bool absInfo(int fd, int code, AbsInfo *info) override
    {
        input_absinfo abs;
        if (::ioctl(fd, EVIOCGABS(code), &abs) != 0)
            return false;
        *info = { abs.value, abs.minimum, abs.maximum };
        return true;
    }

    QByteArray keyBits(int fd) override
    {
        QByteArray bits(KEY_MAX / 8 + 1, '\0');
        if (::ioctl(fd, EVIOCGKEY(bits.size()), bits.data()) < 0)
            return QByteArray();
        return bits;
    }

    int read(int fd, std::vector<Event> &out, int max) override
    {
        input_event buffer[ReadBatch];
        const size_t want = sizeof(input_event) * static_cast<size_t>(std::clamp(max, 1, ReadBatch));
        ssize_t n;
        do {
            n = ::read(fd, buffer, want);
        } while (n < 0 && errno == EINTR);
        if (n < 0)
            return -errno;
        const int count = static_cast<int>(n / static_cast<ssize_t>(sizeof(input_event)));
        for (int i = 0; i < count; ++i)
            out.push_back({ buffer[i].type, buffer[i].code, buffer[i].value });
        return count;
    }

    void close(int fd) override { ::close(fd); }

    void watch(int fd, std::function<void()> ready) override
    {
        auto *notifier = new QSocketNotifier(fd, QSocketNotifier::Read, &m_context);
        QObject::connect(notifier, &QSocketNotifier::activated, &m_context, std::move(ready));
        m_notifiers.insert(fd, notifier);
    }

    void unwatch(int fd) override
    {
        if (QSocketNotifier *notifier = m_notifiers.take(fd)) {
            notifier->setEnabled(false);
            notifier->deleteLater();   // it may be the one whose signal runs now
        }
    }

    bool watchDirectory(const QString &dir, std::function<void()> changed) override
    {
        if (!m_watcher) {
            m_watcher = new QFileSystemWatcher(&m_context);
            QObject::connect(m_watcher, &QFileSystemWatcher::directoryChanged, &m_context, [this](const QString &path) {
                if (const auto callback = m_folders.value(path))
                    callback();
            });
        }
        if (!m_watcher->directories().contains(dir) && !m_watcher->addPath(dir))
            return false;
        m_folders.insert(dir, std::move(changed));
        return true;
    }

    void unwatchDirectory(const QString &dir) override
    {
        m_folders.remove(dir);
        if (m_watcher)
            m_watcher->removePath(dir);
    }

    // udev's database says what a node is (input_id sets ID_INPUT_JOYSTICK for a pad); the file is
    // world-readable, so the shell needs no libudev for it.
    bool isJoystick(const QString &path) override
    {
        struct stat st;
        if (::stat(QFile::encodeName(path).constData(), &st) != 0 || !S_ISCHR(st.st_mode))
            return false;
        QFile db(QStringLiteral("/run/udev/data/c%1:%2").arg(major(st.st_rdev)).arg(minor(st.st_rdev)));
        if (!db.open(QIODevice::ReadOnly))
            return false;
        while (!db.atEnd()) {
            if (db.readLine().trimmed() == "E:ID_INPUT_JOYSTICK=1")
                return true;
        }
        return false;
    }

private:
    QObject m_context;   // the notifiers' and the watcher's parent, and their connections' context
    QHash<int, QSocketNotifier *> m_notifiers;
    QFileSystemWatcher *m_watcher = nullptr;
    QHash<QString, std::function<void()>> m_folders;
};
#endif

std::unique_ptr<PadIo> platformIo()
{
#ifdef Q_OS_LINUX
    return std::make_unique<PosixPadIo>();
#else
    return nullptr;   // no evdev: start() finds nothing
#endif
}
} // namespace

struct PadDevices::Pad
{
    int id = 0;
    QString path;
    int fd = -1;
    // SYN_DROPPED seen: the events up to the next SYN_REPORT are void, then the state is read again.
    bool dropping = false;
};

PadDevices::PadDevices(QObject *parent)
    : PadDevices(Mode::Shell, nullptr, parent)
{
}

PadDevices::PadDevices(Mode mode, PadIo *io, QObject *parent)
    : QObject(parent)
    , m_mode(mode)
    , m_ownIo(io ? nullptr : platformIo())
    , m_io(io ? io : m_ownIo.get())
{
    m_timer.setInterval(1000);
    connect(&m_timer, &QTimer::timeout, this, &PadDevices::scan);
}

PadDevices::~PadDevices()
{
    // Closes the descriptors and says nothing: whoever listens may already be half destroyed.
    m_timer.stop();
    if (m_started && m_io && m_mode == Mode::App)
        m_io->unwatchDirectory(QString::fromLatin1(InputDir));
    closeAll(false);
}

void PadDevices::start()
{
    if (m_started || !m_io)
        return;
    m_started = true;
    if (m_mode == Mode::Shell)
        m_timer.start();
    else if (!m_io->watchDirectory(QString::fromLatin1(InputDir), [this] { scan(); }))
        qWarning("ruya-apphost: cannot watch %s: a pad made later is not seen", InputDir);
    scan();
}

void PadDevices::stop()
{
    m_started = false;
    m_timer.stop();
    if (m_io && m_mode == Mode::App)
        m_io->unwatchDirectory(QString::fromLatin1(InputDir));
    m_conflict = false;
    closeAll(true);
}

void PadDevices::closeAll(bool report)
{
    const auto pads = m_pads.values();
    for (Pad *pad : pads)
        drop(pad, report);
    m_ignored.clear();
}

void PadDevices::mockPad(int id)
{
    auto *pad = new Pad;
    pad->id = id;
    pad->path = QStringLiteral("mock:%1").arg(id);
    m_pads.insert(pad->path, pad);
}

void PadDevices::scan()
{
    if (!m_started || !m_io)
        return;
    if (m_mode == Mode::Shell)
        scanShell();
    else
        scanApp();
}

void PadDevices::scanShell()
{
    const QStringList nodes = m_io->nodes(QString::fromLatin1(InputDir));
    QSet<QString> present;
    for (const QString &path : nodes) {
        present.insert(path);
        if (m_pads.contains(path) || m_ignored.contains(path) || !m_io->isJoystick(path))
            continue;
        // Not readable (no ACL for ruya-shell): silently not ours.
        const int fd = m_io->open(path, OpenFlags);
        if (fd < 0)
            continue;
        // ruya-input's virtual pads (phys "ruya-input/pad<n>", 06 section 3) are never read, whoever may
        // open them: they carry a game's input, not a physical pad's.
        if (m_io->phys(fd).startsWith("ruya-input/")) {
            m_io->close(fd);
            m_ignored.insert(path);
            continue;
        }
        adopt(path, fd);
    }
    // A node that went away may come back as another device under the same name.
    m_ignored.intersect(present);
}

// Every node not read now is tried, at every change of the folder: one that gave EACCES before its ACL
// opens once the ACL is set (the folder's watch reports the attribute change), and a node name the kernel
// gave a new device is never remembered as "not pad1". Nodes of other pads open and close again at once.
void PadDevices::scanApp()
{
    const QStringList nodes = m_io->nodes(QString::fromLatin1(InputDir));
    const QSet<QString> present(nodes.cbegin(), nodes.cend());
    // A node that is no longer listed is gone, even before its read says so.
    const auto held = m_pads.values();
    for (Pad *pad : held) {
        if (!present.contains(pad->path))
            drop(pad);
    }
    QList<QPair<QString, int>> found;
    for (const QString &path : nodes) {
        if (m_pads.contains(path))
            continue;
        // Not openable: another profile's or a physical pad (no ACL for this user), not yet (EACCES until
        // the ACL arrives), or gone again.
        const int fd = m_io->open(path, OpenFlags);
        if (fd < 0)
            continue;
        if (m_io->phys(fd) != AppPadPhys) {
            m_io->close(fd);
            continue;
        }
        found.append({ path, fd });
    }
    if (m_pads.size() + found.size() > 1) {
        // Two nodes call themselves seat 1's pad: one of them is not the service's, and nothing says which.
        for (const auto &node : std::as_const(found))
            m_io->close(node.second);
        closeAll(true);   // each reported gone: its keys are released
        if (!m_conflict)
            qWarning("ruya-apphost: two %s nodes; reading none", AppPadPhys);
        m_conflict = true;
        return;
    }
    m_conflict = false;
    if (!found.isEmpty())
        adopt(found.first().first, found.first().second);
}

void PadDevices::adopt(const QString &path, int fd)
{
    auto *pad = new Pad;
    pad->id = m_nextId++;
    pad->path = path;
    pad->fd = fd;
    m_pads.insert(path, pad);
    if (m_mode == Mode::Shell)
        qInfo("ruya-shell: input fallback reads %s", qPrintable(path));
    else
        qInfo("ruya-apphost: reads %s at %s", AppPadPhys, qPrintable(path));
    for (int code : { PadMapper::AbsX, PadMapper::AbsY }) {
        PadIo::AbsInfo info;
        if (m_io->absInfo(fd, code, &info))
            emit axisRange(pad->id, code, info.minimum, info.maximum);
    }
    m_io->watch(fd, [this, fd] { readFrom(fd); });
}

// The kernel's buffer overflowed (SYN_DROPPED): events were lost, so a release may be among them.
// The pad's state is read again and fed as events; the mapper presses what is newly down and
// releases what is no longer down, and ignores the rest.
void PadDevices::resync(Pad *pad)
{
    const QByteArray keys = m_io->keyBits(pad->fd);
    if (!keys.isEmpty()) {
        for (int code : PadMapper::Buttons)
            emit padEvent(pad->id, PadMapper::EvKey, code, testBit(keys, code) ? 1 : 0);
    }
    for (int code : PadMapper::Axes) {
        PadIo::AbsInfo info;
        if (m_io->absInfo(pad->fd, code, &info) && info.maximum > info.minimum)
            emit padEvent(pad->id, PadMapper::EvAbs, code, info.value);
    }
}

void PadDevices::readFrom(int fd)
{
    Pad *pad = nullptr;
    for (Pad *p : std::as_const(m_pads)) {
        if (p->fd == fd)
            pad = p;
    }
    if (!pad)
        return;
    std::vector<PadIo::Event> events;
    for (;;) {
        events.clear();
        const int n = m_io->read(fd, events, ReadBatch);
        if (n == -EAGAIN)
            return;
        if (n <= 0) {   // ENODEV (the pad is gone), another error, or the end of the file
            lost(pad);
            return;
        }
        for (const PadIo::Event &ev : events) {
            if (ev.type == EvSyn) {
                if (ev.code == SynDropped)
                    pad->dropping = true;
                else if (ev.code == SynReport && pad->dropping) {
                    pad->dropping = false;
                    resync(pad);
                }
            } else if (!pad->dropping && (ev.type == PadMapper::EvKey || ev.type == PadMapper::EvAbs)) {
                emit padEvent(pad->id, ev.type, ev.code, ev.value);
            }
        }
    }
}

// A pad whose read failed. In the app's mode the folder is read again at once: if one pad1 is left,
// it is read.
void PadDevices::lost(Pad *pad)
{
    drop(pad);
    if (m_mode == Mode::App)
        scan();
}

void PadDevices::drop(Pad *pad, bool report)
{
    m_pads.remove(pad->path);
    if (pad->fd >= 0 && m_io) {
        m_io->unwatch(pad->fd);
        m_io->close(pad->fd);
    }
    const int id = pad->id;
    delete pad;
    if (report)
        emit gone(id);
}
