#include "KitUiWriter.h"

#include "AppGate.h"
#include "Audio.h"
#include "DeviceSettings.h"
#include "Input.h"
#include "InputSource.h"
#include "ThemeSource.h"

#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonValue>

#include <algorithm>
#include <cmath>
#include <utility>

#ifdef Q_OS_LINUX
#include <QDir>

#include <cerrno>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

namespace {

#ifdef Q_OS_LINUX
// The platform's steps: plain system calls on the encoded path, none of which follows a symbolic link
// (lstat, mkdir, open with O_NOFOLLOW, lsetxattr, rename and unlink act on the link itself).
class PosixKitUiFs : public KitUiFs
{
public:
    using KitUiFs::KitUiFs;

    qint64 uidOf(const QString &user) override { return AppGate::uidOf(user); }

    bool makeDir(const QString &path) override
    {
        if (::mkdir(QFile::encodeName(path).constData(), 0700) != 0 && errno != EEXIST)
            return false;
        return ownDir(path);
    }

    bool ownDir(const QString &path) override
    {
        struct stat st;
        return ::lstat(QFile::encodeName(path).constData(), &st) == 0 && S_ISDIR(st.st_mode)
            && st.st_uid == ::getuid();
    }

    QStringList dirsIn(const QString &path) override
    {
        return QDir(path).entryList(QDir::Dirs | QDir::Hidden | QDir::NoSymLinks | QDir::NoDotAndDotDot);
    }

    // On the folder itself, opened without following a link (fchmodat's AT_SYMLINK_NOFOLLOW needs a
    // newer system call than a hardened unit may allow).
    bool setMode(const QString &path, int mode) override
    {
        const int fd = ::open(QFile::encodeName(path).constData(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0)
            return false;
        const bool ok = ::fchmod(fd, static_cast<mode_t>(mode)) == 0;
        ::close(fd);
        return ok;
    }

    bool setAcl(const QString &path, UserAcl::Kind kind, const QByteArray &xattr) override
    {
        return UserAcl::set(QFile::encodeName(path), kind, xattr);
    }

    bool writeNew(const QString &path, const QByteArray &bytes) override
    {
        const QByteArray name = QFile::encodeName(path);
        if (::unlink(name.constData()) != 0 && errno != ENOENT)
            return false;
        const int fd = ::open(name.constData(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0640);
        if (fd < 0)
            return false;
        qsizetype done = 0;
        while (done < bytes.size()) {
            const ssize_t n = ::write(fd, bytes.constData() + done, static_cast<size_t>(bytes.size() - done));
            if (n < 0 && errno == EINTR)
                continue;
            if (n <= 0) {
                ::close(fd);
                return false;
            }
            done += n;
        }
        return ::close(fd) == 0;
    }

    bool rename(const QString &from, const QString &to) override
    {
        return ::rename(QFile::encodeName(from).constData(), QFile::encodeName(to).constData()) == 0;
    }

    bool remove(const QString &path) override
    {
        return ::unlink(QFile::encodeName(path).constData()) == 0 || errno == ENOENT;
    }

    bool removeDir(const QString &path) override
    {
        return ::rmdir(QFile::encodeName(path).constData()) == 0;
    }
};
#endif

}

KitUiWriter::KitUiWriter(QObject *parent)
    : QObject(parent)
{
    m_timer.setSingleShot(true);
    m_timer.setInterval(DebounceMs);
    connect(&m_timer, &QTimer::timeout, this, &KitUiWriter::write);
#ifdef Q_OS_LINUX
    m_fs = new PosixKitUiFs(this);
#endif
}

void KitUiWriter::setDirectory(const QString &directory)
{
    if (m_directory == directory)
        return;
    m_directory = directory;
    m_open.clear();
    m_written.clear();
    emit directoryChanged();
    schedule();
}

void KitUiWriter::setUsers(const QStringList &users)
{
    if (m_users == users)
        return;
    m_users = users;
    emit usersChanged();
    schedule();
}

void KitUiWriter::setFs(KitUiFs *fs)
{
    if (m_fs == fs)
        return;
    m_fs = fs;
    m_open.clear();
    m_written.clear();
    emit fsChanged();
    schedule();
}

void KitUiWriter::componentComplete()
{
    m_complete = true;
    if (QQmlEngine *engine = qmlEngine(this)) {
        m_theme = engine->singletonInstance<ThemeSource *>("RuyaKit", "ThemeSource");
        m_input = engine->singletonInstance<InputSource *>("RuyaKit", "InputSource");
        m_settings = engine->singletonInstance<DeviceSettings *>("RuyaShell", "DeviceSettings");
        m_audio = engine->singletonInstance<Audio *>("RuyaShell", "Audio");
        m_seats = engine->singletonInstance<Input *>("RuyaShell", "Input");
    }
    if (m_theme) {
        for (auto signal : {&ThemeSource::themeChanged, &ThemeSource::tierChanged, &ThemeSource::uiScaleChanged,
                            &ThemeSource::reducedMotionChanged, &ThemeSource::safeAreaChanged,
                            &ThemeSource::languageChanged})
            connect(m_theme, signal, this, &KitUiWriter::schedule);
    }
    if (m_input) {
        connect(m_input, &InputSource::activeFamilyChanged, this, &KitUiWriter::schedule);
        connect(m_input, &InputSource::confirmButtonChanged, this, &KitUiWriter::schedule);
    }
    if (m_settings)
        connect(m_settings, &DeviceSettings::soundThemeChanged, this, &KitUiWriter::schedule);
    if (m_audio)
        connect(m_audio, &Audio::channelVolumesChanged, this, &KitUiWriter::schedule);
    if (m_seats) {
        for (auto signal : {&Input::playersChanged, &Input::devicesChanged, &Input::confirmButtonsChanged})
            connect(m_seats, signal, this, &KitUiWriter::schedule);
    }
    schedule();
}

QString KitUiWriter::pad1Confirm(const QVariantList &players, const QVariantList &devices,
                                 const QVariantMap &confirmButtons)
{
    QString pad;
    for (const QVariant &player : players) {
        const QVariantMap seat = player.toMap();
        if (seat.value(QStringLiteral("slot")).toUInt() == 1) {
            pad = seat.value(QStringLiteral("device_id")).toString();
            break;
        }
    }
    if (pad.isEmpty())
        return QString();
    QString family;
    for (const QVariant &device : devices) {
        const QVariantMap d = device.toMap();
        if (d.value(QStringLiteral("id")).toString() == pad) {
            family = d.value(QStringLiteral("family")).toString();
            break;
        }
    }
    return InputSource::acceptPositionOf(family, confirmButtons.value(pad, QStringLiteral("family")).toString());
}

double KitUiWriter::soundGain(const QVariantMap &channelVolumes)
{
    const QVariant ui = channelVolumes.value(QStringLiteral("ui"));
    bool ok = false;
    const double percent = ui.toDouble(&ok);
    if (!ui.isValid() || !ok || std::isnan(percent))
        return 1.0;   // unset: as SoundPlayer, full gain
    return std::clamp(percent / 100.0, 0.0, 1.0);
}

QByteArray KitUiWriter::document() const
{
    if (!m_theme || !m_input || !m_settings || !m_audio || !m_seats)
        return QByteArray();
    // ui-v1's fields, one row each (docs/specs/schemas/ui-v1.json): a new field is one row here, one in
    // the schema, and the connection of its change signal in componentComplete().
    using Value = QJsonValue (*)(const KitUiWriter &);
    static const std::pair<const char *, Value> fields[] = {
        {"version", [](const KitUiWriter &) { return QJsonValue(Version); }},
        {"theme", [](const KitUiWriter &w) { return QJsonValue(w.m_theme->theme()); }},
        {"tier", [](const KitUiWriter &w) { return QJsonValue(w.m_theme->tier()); }},
        {"uiScale", [](const KitUiWriter &w) { return QJsonValue(w.m_theme->uiScale()); }},
        {"reducedMotion", [](const KitUiWriter &w) { return QJsonValue(w.m_theme->reducedMotion()); }},
        {"safeArea", [](const KitUiWriter &w) { return QJsonValue(w.m_theme->safeArea()); }},
        {"language", [](const KitUiWriter &w) { return QJsonValue(w.m_theme->language()); }},
        {"confirmButton", [](const KitUiWriter &w) { return QJsonValue(w.m_input->confirmButton()); }},
        {"padFamily", [](const KitUiWriter &w) { return QJsonValue(w.m_input->activeFamily()); }},
        {"pad1Confirm", [](const KitUiWriter &w) {
             return QJsonValue(pad1Confirm(w.m_seats->players(), w.m_seats->devices(), w.m_seats->confirmButtons()));
         }},
        {"soundTheme", [](const KitUiWriter &w) { return QJsonValue(w.m_settings->soundTheme()); }},
        {"uiSoundGain", [](const KitUiWriter &w) { return QJsonValue(soundGain(w.m_audio->channelVolumes())); }},
    };
    QJsonObject ui;
    for (const auto &[key, value] : fields)
        ui.insert(QLatin1String(key), value(*this));
    return QJsonDocument(ui).toJson(QJsonDocument::Compact);
}

void KitUiWriter::schedule()
{
    if (!m_complete)
        return;
    const bool was = m_timer.isActive();
    m_timer.start();   // a burst of changes is one write
    if (!was)
        emit pendingChanged();
}

QString KitUiWriter::folderOf(const QString &user) const
{
    return m_directory + QLatin1Char('/') + user;
}

void KitUiWriter::write()
{
    emit pendingChanged();   // the timer has fired
    const QByteArray doc = document();
    if (!m_fs || doc.isEmpty()) {
        qWarning("ruya-shell: no ui.json written: %s", m_fs ? "the kit's sources are missing"
                                                            : "no file system for it on this host");
        return;
    }
    if (!m_fs->ownDir(m_directory)) {
        qWarning("ruya-shell: %s is not a folder of the shell: no ui.json written", qPrintable(m_directory));
        return;
    }
    // Close every folder of a user no longer listed: those of this run and those left on the disk.
    const QSet<QString> listed(m_users.cbegin(), m_users.cend());
    const QStringList onDisk = m_fs->dirsIn(m_directory);
    QSet<QString> stale(onDisk.cbegin(), onDisk.cend());
    stale.unite(m_open);
    for (const QString &user : std::as_const(stale)) {
        if (!listed.contains(user))
            close(user);
    }
    QSet<QString> done;
    for (const QString &user : std::as_const(m_users)) {   // in the list's order
        if (done.contains(user))
            continue;
        done.insert(user);
        if (!UserAcl::plainName(user)) {
            qWarning("ruya-shell: %s is not a plain user name: no ui.json for it", qPrintable(user));
            continue;
        }
        if (!m_open.contains(user) && !open(user))
            continue;
        if (m_written.value(user) == doc)
            continue;
        if (writeFile(user, doc))
            m_written.insert(user, doc);
        else
            m_written.remove(user);
    }
}

bool KitUiWriter::open(const QString &user)
{
    const qint64 uid = m_fs->uidOf(user);
    if (uid <= 0 || uid == AppGate::shellUid()) {
        qWarning("ruya-shell: %s is no Unix user, root or the shell itself: no ui.json for it", qPrintable(user));
        return false;
    }
    // owner rwx, user:<user> r-x, nobody else anything; the default ACL gives ui.json user:<user>:r--
    // (its mode 0640 masks the x).
    const QByteArray acl = UserAcl::xattr(UserAcl::All, static_cast<uint32_t>(uid), UserAcl::ReadExecute);
    const QString path = folderOf(user);
    const char *step = nullptr;
    if (!m_fs->makeDir(path))
        step = "mkdir";
    else if (!m_fs->setMode(path, 0750))
        step = "chmod";
    else if (!m_fs->setAcl(path, UserAcl::Kind::Access, acl))
        step = "access acl";
    else if (!m_fs->setAcl(path, UserAcl::Kind::Default, acl))
        step = "default acl";
    if (step) {
        qWarning("ruya-shell: ui.json folder for %s failed at %s", qPrintable(user), step);
        close(user);   // never a half-made folder
        return false;
    }
    m_open.insert(user);
    qInfo("ruya-shell: ui.json folder %s (uid %lld): mode 0750, acl user:%s:r-x", qPrintable(path), uid,
          qPrintable(user));
    return true;
}

void KitUiWriter::close(const QString &user)
{
    m_open.remove(user);
    m_written.remove(user);
    if (!UserAcl::plainName(user)) {
        qWarning("ruya-shell: %s in %s is not a plain name: left alone", qPrintable(user), qPrintable(m_directory));
        return;
    }
    const QString path = folderOf(user);
    if (!m_fs->ownDir(path))
        return;   // gone already (or not a folder of the shell)
    // Shut first: 0700 sets the ACL mask to ---, so the user's entry gives nothing even if a file stays.
    m_fs->setMode(path, 0700);
    m_fs->remove(path + QLatin1Char('/') + FileName);
    m_fs->remove(path + QLatin1Char('/') + TempName);
    if (m_fs->removeDir(path))
        qInfo("ruya-shell: ui.json folder %s removed", qPrintable(path));
    else
        qWarning("ruya-shell: cannot remove %s (closed: mode 0700)", qPrintable(path));
}

bool KitUiWriter::writeFile(const QString &user, const QByteArray &bytes)
{
    const QString dir = folderOf(user);
    const QString temp = dir + QLatin1Char('/') + TempName;
    if (m_fs->writeNew(temp, bytes) && m_fs->rename(temp, dir + QLatin1Char('/') + FileName))
        return true;
    m_fs->remove(temp);
    qWarning("ruya-shell: cannot write %s/%s", qPrintable(dir), qPrintable(FileName));
    return false;
}
