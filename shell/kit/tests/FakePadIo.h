#pragma once

// A PadIo that plays /dev/input on any host (RUY-1788), for tst_kitpads (PadDevices) and tst_ruyaapphost
// (PadKeys, across the app host library's boundary: a plain interface, no QObject). Nodes have a phys, an
// errno their open fails with (EACCES until "the ACL arrives"), and events a test pushes; a node removed makes
// every descriptor open on it read ENODEV. Every call is logged as "<call> <argument> ...", so a test sees the
// flags asked for and every path touched.

#include "PadIo.h"

#include <QHash>
#include <QList>
#include <QMap>
#include <QStringList>

#include <cerrno>
#include <deque>
#include <functional>

class FakePadIo : public PadIo
{
public:
    static constexpr int EvSyn = 0x00;
    static constexpr int EvKey = 0x01;
    static constexpr int EvAbs = 0x03;

    // A node ("/dev/input/eventN"); not seen until the reader looks again (folderChanged()).
    void addNode(const QString &path, const QByteArray &phys, int openError = 0)
    {
        m_nodes.insert(path, Node{ phys, openError });
    }
    // Its open fails with `error` from now on (0: it opens).
    void setOpenError(const QString &path, int error) { m_nodes[path].openError = error; }
    // The device is gone: the node leaves the folder, every descriptor on it reads ENODEV (not reported yet:
    // call ready() or folderChanged()).
    void removeNode(const QString &path)
    {
        m_nodes.remove(path);
        for (auto it = m_open.begin(); it != m_open.end(); ++it) {
            if (it->path == path)
                it->gone = true;
        }
    }
    // The pad sends one event and a SYN_REPORT, and the descriptors open on it are told.
    void send(const QString &path, int type, int code, int value)
    {
        const QList<int> fds = fdsOf(path);
        for (int fd : fds) {
            m_open[fd].queue.push_back({ type, code, value });
            m_open[fd].queue.push_back({ EvSyn, 0, 0 });
        }
        for (int fd : fds)
            ready(fd);
    }
    // Calls the readiness callback of `fd`, as the event loop would.
    void ready(int fd)
    {
        if (m_watches.contains(fd))
            m_watches.value(fd)();
    }
    // Every descriptor open on `path` is told it is readable (after removeNode: the read fails).
    void readyAll(const QString &path)
    {
        for (int fd : fdsOf(path))
            ready(fd);
    }
    // The folder changed (a node made, removed, given its ACL), as inotify reports it.
    void folderChanged()
    {
        if (m_folderCallback)
            m_folderCallback();
    }

    QList<int> fdsOf(const QString &path) const
    {
        QList<int> fds;
        for (auto it = m_open.cbegin(); it != m_open.cend(); ++it) {
            if (it->path == path)
                fds.append(it.key());
        }
        return fds;
    }
    int openCount() const { return static_cast<int>(m_open.size()); }
    QStringList calls() const { return m_calls; }
    void clearCalls() { m_calls.clear(); }
    QString watchedFolder() const { return m_folder; }

    // PadIo
    QStringList nodes(const QString &dir) override
    {
        m_calls.append(QStringLiteral("nodes ") + dir);
        QStringList paths;
        for (auto it = m_nodes.cbegin(); it != m_nodes.cend(); ++it) {
            if (it.key().startsWith(dir + QLatin1Char('/')))
                paths.append(it.key());
        }
        return paths;
    }
    int open(const QString &path, int flags) override
    {
        m_calls.append(QStringLiteral("open %1 %2").arg(path).arg(flags));
        const auto node = m_nodes.constFind(path);
        if (node == m_nodes.cend())
            return -ENOENT;
        if (node->openError)
            return -node->openError;
        const int fd = m_nextFd++;
        m_open.insert(fd, Open{ path });
        return fd;
    }
    QByteArray phys(int fd) override
    {
        m_calls.append(QStringLiteral("phys %1").arg(fd));
        const auto open = m_open.constFind(fd);
        return open == m_open.cend() ? QByteArray() : m_nodes.value(open->path).phys;
    }
    bool absInfo(int fd, int code, AbsInfo *info) override
    {
        m_calls.append(QStringLiteral("absInfo %1 %2").arg(fd).arg(code));
        if (code != 0 && code != 1)
            return false;
        *info = { 0, -32768, 32767 };
        return true;
    }
    QByteArray keyBits(int fd) override
    {
        m_calls.append(QStringLiteral("keyBits %1").arg(fd));
        return QByteArray(96, '\0');
    }
    int read(int fd, std::vector<Event> &out, int max) override
    {
        const auto open = m_open.find(fd);
        if (open == m_open.end())
            return -EBADF;
        if (open->gone)
            return -ENODEV;
        if (open->queue.empty())
            return -EAGAIN;
        int count = 0;
        while (!open->queue.empty() && count < max) {
            out.push_back(open->queue.front());
            open->queue.pop_front();
            ++count;
        }
        return count;
    }
    void close(int fd) override
    {
        m_calls.append(QStringLiteral("close %1").arg(fd));
        m_open.remove(fd);
        m_watches.remove(fd);
    }
    void watch(int fd, std::function<void()> ready) override
    {
        m_calls.append(QStringLiteral("watch %1").arg(fd));
        m_watches.insert(fd, std::move(ready));
    }
    void unwatch(int fd) override
    {
        m_calls.append(QStringLiteral("unwatch %1").arg(fd));
        m_watches.remove(fd);
    }
    bool watchDirectory(const QString &dir, std::function<void()> changed) override
    {
        m_calls.append(QStringLiteral("watchDirectory ") + dir);
        m_folder = dir;
        m_folderCallback = std::move(changed);
        return true;
    }
    void unwatchDirectory(const QString &dir) override
    {
        m_calls.append(QStringLiteral("unwatchDirectory ") + dir);
        m_folder.clear();
        m_folderCallback = nullptr;
    }
    bool isJoystick(const QString &path) override
    {
        m_calls.append(QStringLiteral("isJoystick ") + path);
        return m_nodes.contains(path);   // every node a test makes is a pad
    }

private:
    struct Node
    {
        QByteArray phys;
        int openError = 0;
    };
    struct Open
    {
        QString path;
        std::deque<Event> queue;
        bool gone = false;
    };

    QMap<QString, Node> m_nodes;
    QMap<int, Open> m_open;
    QHash<int, std::function<void()>> m_watches;
    std::function<void()> m_folderCallback;
    QString m_folder;
    QStringList m_calls;
    int m_nextFd = 3;
};
