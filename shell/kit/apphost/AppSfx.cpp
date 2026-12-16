#include "AppSfx.h"

#include "CuePlayer.h"
#include "KitUiReader.h"
#include "UiJson.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonValue>
#include <QtGlobal>

namespace {

// The cue files a theme folder's theme.json names, by cue key, as absolute paths: only a plain file name of
// that folder that exists counts (a path out of the folder never does). Empty for a folder without a readable,
// sane theme.json.
QHash<QString, QString> cuesOf(const QString &folder)
{
    QHash<QString, QString> files;
    QFile file(folder + QStringLiteral("/theme.json"));
    if (!file.open(QIODevice::ReadOnly) || file.size() > AppSfx::MaxThemeBytes)
        return files;
    const QJsonObject cues = QJsonDocument::fromJson(file.read(AppSfx::MaxThemeBytes)).object()
                                 .value(QLatin1String("cues")).toObject();
    for (auto it = cues.begin(); it != cues.end(); ++it) {
        const QString name = it.value().toString();
        const QString path = folder + QLatin1Char('/') + name;
        if (RuyaKit::UiJson::plainName(name) && QFileInfo(path).isFile())
            files.insert(it.key(), path);
    }
    return files;
}

}

AppSfx::AppSfx(KitUiReader *reader, CuePlayer *player, const QString &soundsDir, QObject *parent)
    : Sfx(parent)
    , m_reader(reader)
    , m_player(player)
    , m_soundsDir(soundsDir)
    , m_dry(qEnvironmentVariableIntValue("RUYA_SOUNDS_DRY") != 0)
{
    if (reader)
        connect(reader, &KitUiReader::changed, this, &AppSfx::apply);
    apply();
}

QString AppSfx::cueKey(Cue cue)
{
    static const char *const keys[] = {"navigate", "select", "back", "error", "open", "close",
                                       "page", "warning", "notification", "volume", "toggle-on", "toggle-off"};
    static_assert(sizeof(keys) / sizeof(keys[0]) == int(Cue::ToggleOff) + 1, "one key per cue");
    return QString::fromLatin1(keys[int(cue)]);
}

qreal AppSfx::baseGain(Cue cue)
{
    switch (cue) {
    case Cue::Navigate: return 0.6;
    case Cue::Volume: return 0.8;
    default: return 1.0;
    }
}

QString AppSfx::soundsDirectory()
{
    const QString dir = qEnvironmentVariable("RUYA_SOUNDS_DIR");
    return dir.isEmpty() ? QStringLiteral(RUYAAPPHOST_SOUNDS_DIR) : dir;
}

QString AppSfx::pulseSocket()
{
    const QString server = qEnvironmentVariable("PULSE_SERVER");
    if (!server.isEmpty())
        return server.startsWith(QLatin1String("unix:")) ? server.mid(5) : server;
    const QString runtime = qEnvironmentVariable("XDG_RUNTIME_DIR");
    return runtime.isEmpty() ? QString() : runtime + QStringLiteral("/pulse/native");
}

CuePlayer *AppSfx::defaultPlayer(QObject *parent)
{
    const QString socket = pulseSocket();
    // A server that is not a path (tcp:...) cannot be looked at: the player tries it.
    const bool isPath = QDir::isAbsolutePath(socket);
    if (socket.isEmpty() || (isPath && !QFileInfo::exists(socket))) {
        qInfo("ruya-apphost: no sound server socket (%s); the UI sounds are off",
              socket.isEmpty() ? "none set" : qPrintable(socket));
        return nullptr;
    }
    return new EffectCuePlayer(parent);
}

void AppSfx::apply()
{
    const QJsonObject ui = m_reader ? m_reader->values() : QJsonObject();
    const QJsonValue gain = ui.value(QLatin1String("uiSoundGain"));
    m_gain = gain.isDouble() ? qBound(0.0, gain.toDouble(), 1.0) : 1.0;

    const QString theme = ui.value(QLatin1String("soundTheme")).toString();
    if (m_resolved && theme == m_theme)
        return;
    m_resolved = true;
    m_theme = theme;
    // The bundled theme's files, with the chosen theme's over them when it is a folder here (a plain path
    // component). A `user:<folder>` theme names no folder here, its files are in ruya-shell's data (A4.5), so
    // its cues are the bundled ones.
    QHash<QString, QString> files = cuesOf(m_soundsDir + QLatin1Char('/') + QLatin1String(BundledTheme));
    if (RuyaKit::UiJson::plainName(theme) && theme != QLatin1String(BundledTheme)) {
        const QHash<QString, QString> chosen = cuesOf(m_soundsDir + QLatin1Char('/') + theme);
        for (auto it = chosen.begin(); it != chosen.end(); ++it)
            files.insert(it.key(), it.value());
    }
    for (int i = 0; i <= int(Cue::ToggleOff); ++i) {
        const QString path = files.value(cueKey(Cue(i)));
        m_files[i] = path.isEmpty() ? QUrl() : QUrl::fromLocalFile(path);
        if (m_player && !m_dry && !path.isEmpty())
            m_player->preload(m_files[i]);
    }
}

void AppSfx::play(Cue cue)
{
    const qreal gain = baseGain(cue) * m_gain;
    const QUrl &file = m_files[int(cue)];
    if (m_dry || !m_player || gain <= 0 || file.isEmpty())
        return;
    m_player->play(file, gain);
}
