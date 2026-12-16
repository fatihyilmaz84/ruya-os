#include "KitUiReader.h"

#include "UiJson.h"

#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonParseError>

#include <cstring>

#ifdef Q_OS_UNIX
#include <pwd.h>
#include <unistd.h>
#endif

namespace {

// A plain path component: the folder can only be one directly under the directory (the shell's writer
// refuses the same names for the folders it makes, UserAcl::plainName).
bool plainName(const QString &user)
{
    return !user.isEmpty() && !user.startsWith(QLatin1Char('.')) && !user.contains(QLatin1Char('/'))
        && !user.contains(QLatin1Char('\\')) && !user.contains(QChar(0));
}

}

KitUiReader::KitUiReader(const QString &directory, const QString &user, QObject *parent)
    : QObject(parent)
{
    if (!plainName(user)) {
        qWarning("ruya-apphost: no ui.json folder for the user \"%s\": the kit's defaults stay", qPrintable(user));
        return;
    }
    m_folder = directory + QLatin1Char('/') + user;
    // The folder only (a rename ends a watch on the file). Missing now: nothing to watch, the defaults stay.
    if (QFileInfo(m_folder).isDir() && m_watcher.addPath(m_folder))
        connect(&m_watcher, &QFileSystemWatcher::directoryChanged, this, &KitUiReader::reload);
    else
        qWarning("ruya-apphost: cannot watch %s: the kit's defaults stay", qPrintable(m_folder));
    reload();
}

QString KitUiReader::ownUser()
{
#ifdef Q_OS_UNIX
    const struct passwd *pw = ::getpwuid(::getuid());
    return pw && pw->pw_name ? QString::fromLocal8Bit(pw->pw_name) : QString();
#else
    return QString();
#endif
}

QStringList KitUiReader::watched() const
{
    return m_watcher.directories() + m_watcher.files();
}

void KitUiReader::note(const char *state)
{
    if (std::strcmp(state, m_state) == 0)
        return;
    m_state = state;
    const bool good = std::strcmp(state, "read") == 0;
    qInfo("ruya-apphost: %s/%s: %s%s", qPrintable(m_folder), RuyaKit::UiJson::FileName, state,
          good ? "" : "; the values stay");
}

void KitUiReader::reload()
{
    // Only ui.json: a change of the folder is also the writer's temporary file appearing, never read.
    QFile file(m_folder + QLatin1Char('/') + QLatin1String(RuyaKit::UiJson::FileName));
    if (!file.open(QIODevice::ReadOnly)) {
        m_bytes.clear();
        note("missing");
        return;
    }
    const QByteArray bytes = file.read(MaxBytes + 1);
    if (!bytes.isEmpty() && bytes == m_bytes)
        return;   // the same file (the temporary file's event, or a rewrite of the same document)
    m_bytes = bytes;
    if (bytes.size() > MaxBytes) {
        note("too large");
        return;
    }
    QJsonParseError error;
    const QJsonDocument doc = QJsonDocument::fromJson(bytes, &error);
    if (error.error != QJsonParseError::NoError || !doc.isObject()) {
        note("malformed");
        return;
    }
    const QJsonObject values = doc.object();
    if (values.value(QLatin1String("version")).toInt(-1) != RuyaKit::UiJson::Version) {
        note("other version");
        return;
    }
    note("read");
    if (values == m_values)
        return;
    m_values = values;
    emit changed();
}
