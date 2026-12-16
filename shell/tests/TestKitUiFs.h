#pragma once

#include "KitUiWriter.h"
#include "UserAcl.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QStringList>
#include <QTemporaryDir>

#include <cstring>

// KitUiWriter's file system in the tests (RUY-1782, tst_kit_ui_json.qml): real folders and files in a
// temporary folder, and a log of every step that changes something, its path relative to that folder
// ("mkdir ruya-a", "mode ruya-a 750", "acl access ruya-a u::rwx,u:61001:r-x,g::---,m::r-x,o::---",
// "write ruya-a/.ui.json.tmp", "rename ruya-a/.ui.json.tmp ruya-a/ui.json", "remove ...", "rmdir ...").
// The host has no profile users: ruya-a is uid 61001, ruya-b 61002, ruya-root 0, "ruya-a/x" 61003 and
// ".ruya-a" 61004 (not plain names, with a uid), any other unknown.
// The ACL is decoded from the kernel's bytes here, independently of UserAcl::xattr().
class TestKitUiFs : public KitUiFs
{
    Q_OBJECT
    Q_PROPERTY(QString root READ root CONSTANT)

public:
    using KitUiFs::KitUiFs;

    QString root() const { return m_dir.path(); }

    // The log since the last reset(), oldest first.
    Q_INVOKABLE QStringList calls() const { return m_calls; }
    Q_INVOKABLE void clearCalls() { m_calls.clear(); }
    // Empties the folder and the log, and fails no step.
    Q_INVOKABLE void reset()
    {
        const QStringList entries = QDir(root()).entryList(QDir::AllEntries | QDir::Hidden | QDir::NoDotAndDotDot);
        for (const QString &name : entries) {
            const QString path = root() + QLatin1Char('/') + name;
            if (QFileInfo(path).isDir())
                QDir(path).removeRecursively();
            else
                QFile::remove(path);
        }
        m_calls.clear();
        m_fail.clear();
    }
    // Every later step whose log line starts with `prefix` fails ("" for none).
    Q_INVOKABLE void failStep(const QString &prefix) { m_fail = prefix; }
    // The text of a file, "" when there is none.
    Q_INVOKABLE QString read(const QString &rel) const
    {
        QFile f(root() + QLatin1Char('/') + rel);
        return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
    }
    Q_INVOKABLE bool exists(const QString &rel) const { return QFileInfo::exists(root() + QLatin1Char('/') + rel); }
    // A folder with a ui.json, as an earlier run would have left it.
    Q_INVOKABLE void leaveFolder(const QString &rel)
    {
        QDir(root()).mkpath(rel);
        QFile f(root() + QLatin1Char('/') + rel + QStringLiteral("/ui.json"));
        if (f.open(QIODevice::WriteOnly))
            f.write("{}");
    }

    qint64 uidOf(const QString &user) override
    {
        // Two names that are not plain have a uid here, so that the writer's own plain-name guard (not this
        // lookup's "unknown") is what keeps them out (RUY-1794).
        static const QHash<QString, qint64> uids{
            {QStringLiteral("ruya-a"), 61001}, {QStringLiteral("ruya-b"), 61002}, {QStringLiteral("ruya-root"), 0},
            {QStringLiteral("ruya-a/x"), 61003}, {QStringLiteral(".ruya-a"), 61004}};
        return uids.value(user, -1);
    }
    bool makeDir(const QString &path) override
    {
        if (!log(QStringLiteral("mkdir ") + rel(path)))
            return false;
        QDir().mkdir(path);
        return ownDir(path);
    }
    bool ownDir(const QString &path) override
    {
        const QFileInfo info(path);
        return info.isDir() && !info.isSymLink();
    }
    QStringList dirsIn(const QString &path) override
    {
        return QDir(path).entryList(QDir::Dirs | QDir::Hidden | QDir::NoSymLinks | QDir::NoDotAndDotDot);
    }
    bool setMode(const QString &path, int mode) override
    {
        return log(QStringLiteral("mode %1 %2").arg(rel(path)).arg(mode, 0, 8));
    }
    bool setAcl(const QString &path, UserAcl::Kind kind, const QByteArray &xattr) override
    {
        return log(QStringLiteral("acl %1 %2 %3")
                       .arg(kind == UserAcl::Kind::Access ? QStringLiteral("access") : QStringLiteral("default"),
                            rel(path), decode(xattr)));
    }
    bool writeNew(const QString &path, const QByteArray &bytes) override
    {
        if (!log(QStringLiteral("write ") + rel(path)))
            return false;
        QFile::remove(path);
        QFile f(path);
        return f.open(QIODevice::WriteOnly | QIODevice::NewOnly) && f.write(bytes) == bytes.size();
    }
    bool rename(const QString &from, const QString &to) override
    {
        if (!log(QStringLiteral("rename %1 %2").arg(rel(from), rel(to))))
            return false;
        QFile::remove(to);   // the host's rename does not replace; the platform's does, in one step
        return QFile::rename(from, to);
    }
    bool remove(const QString &path) override
    {
        if (!log(QStringLiteral("remove ") + rel(path)))
            return false;
        QFile::remove(path);
        return !QFileInfo::exists(path);
    }
    bool removeDir(const QString &path) override
    {
        return log(QStringLiteral("rmdir ") + rel(path)) && QDir().rmdir(path);
    }

    // "u::rwx,u:61001:r-x,g::---,m::r-x,o::---" from the kernel's xattr bytes, or "bad: <why>".
    static QString decode(const QByteArray &bytes)
    {
        if (bytes.size() < 4 || (bytes.size() - 4) % 8 != 0)
            return QStringLiteral("bad: size %1").arg(bytes.size());
        quint32 version;
        std::memcpy(&version, bytes.constData(), 4);
        if (version != 2)
            return QStringLiteral("bad: version %1").arg(version);
        QStringList out;
        for (int at = 4; at < bytes.size(); at += 8) {
            quint16 tag, perm;
            quint32 id;
            std::memcpy(&tag, bytes.constData() + at, 2);
            std::memcpy(&perm, bytes.constData() + at + 2, 2);
            std::memcpy(&id, bytes.constData() + at + 4, 4);
            const QString bits = QString(QLatin1Char(perm & 4 ? 'r' : '-')) + QLatin1Char(perm & 2 ? 'w' : '-')
                + QLatin1Char(perm & 1 ? 'x' : '-');
            const QString who = tag == 0x01 ? QStringLiteral("u:") : tag == 0x02 ? QStringLiteral("u:%1").arg(id)
                : tag == 0x04 ? QStringLiteral("g:") : tag == 0x10 ? QStringLiteral("m:")
                : tag == 0x20 ? QStringLiteral("o:") : QStringLiteral("?%1:").arg(tag);
            const bool needsId = tag == 0x02;
            if (!needsId && id != 0xffffffffu)
                return QStringLiteral("bad: id %1 on tag %2").arg(id).arg(tag);
            out << who + QLatin1Char(':') + bits;
        }
        return out.join(QLatin1Char(','));
    }

private:
    QString rel(const QString &path) const
    {
        return path.startsWith(root() + QLatin1Char('/')) ? path.mid(root().size() + 1) : QStringLiteral("!") + path;
    }
    // Logs a step; false when the test made it fail.
    bool log(const QString &line)
    {
        m_calls << line;
        return m_fail.isEmpty() || !line.startsWith(m_fail);
    }

    QTemporaryDir m_dir;
    QStringList m_calls;
    QString m_fail;
};
