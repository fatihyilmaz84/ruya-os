#pragma once

#include "InputSource.h"
#include "Sfx.h"
#include "ThemeSource.h"

#include "ArtPalette.h"

#include <QByteArray>
#include <QPointer>
#include <QQmlNetworkAccessManagerFactory>
#include <QString>
#include <QUrl>

#include <functional>

class DeviceSettings;
class DisplayControl;
class Input;

// The shell as RuyaKit's host (ADR-015 A2): the providers behind the kit's three adapter singletons, and
// the fetcher of its art from the network (A3.4). None is a QML type: the kit's ThemeSource, Sfx and
// InputSource are.
namespace ShellKit {

// Registers the three providers below with RuyaKit, and ShellArtFetcher for http and https. The one
// place the shell does it: main.cpp and the test host call it once, before their first engine.
void install();

// Sets up one engine of the shell before it loads anything: its network access (ShellNetworkFactory, a disk
// cache in `cacheDir`). main.cpp and the test host call it for every engine they make.
void setUpEngine(QQmlEngine *engine, const QString &cacheDir);

}

// The network access of the shell's engines (RUY-1480): every manager an engine makes (its own, its type
// loader's, its image reader's) gets a QNetworkDiskCache on one directory, at most MaxCacheBytes. A remote
// picture an Image has loaded is then on disk when ArtPalette's fetch asks for it (ShellArtFetcher reads
// the cache, and AppArt and the top bar ask only once the picture is Ready), so it is downloaded once. The
// interim cache until one fetch feeds the Image and the palette (RUY-1518), not a second design. Each
// manager owns its own cache object (a manager owns its cache, and the managers live on different threads);
// they share the directory.
class ShellNetworkFactory : public QQmlNetworkAccessManagerFactory
{
public:
    static constexpr qint64 MaxCacheBytes = 64LL * 1024 * 1024;

    explicit ShellNetworkFactory(const QString &cacheDir);
    QNetworkAccessManager *create(QObject *parent) override;   // any thread
    QString cacheDir() const { return m_dir; }

    // The shell's cache directory: QStandardPaths::CacheLocation + "/art".
    static QString defaultCacheDir();

private:
    const QString m_dir;
};

// RuyaKit's art fetcher for http and https (RuyaKit::setArtFetcher): a GET through the engine's network
// access manager that reads its disk cache first (the network on a miss), redirects only to an equally safe
// scheme, ended after DownloadTimeoutMs without progress or above MaxDownloadBytes, the reply parented to the
// kit's context.
// Empty bytes on any failure.
namespace ShellArtFetcher {

constexpr qint64 MaxDownloadBytes = ArtPalette::MaxArtBytes;   // more is refused by the kit anyway
constexpr int DownloadTimeoutMs = 15000;   // a download that stalls this long is a failure

void fetch(QQmlEngine *engine, const QUrl &url, QObject *context, std::function<void(QByteArray)> done);

}

// ThemeSource from the engine's DeviceSettings (theme, effects tier, reduced motion, overscan, language)
// and Display (the UI size), so Theme.qml changes live with the shell's settings.
class ShellThemeSource : public ThemeSource
{
    Q_OBJECT

public:
    ShellThemeSource(DeviceSettings *settings, DisplayControl *display, QObject *parent = nullptr);
};

// Sfx's sink: each cue goes to the engine's SoundPlayer (shell/qml/SoundPlayer.qml: gain, ducking, the
// sound themes), looked up on the first cue. Shell QML plays a cue through the kit's Sfx too, so there
// is one way to play one.
class ShellSfx : public Sfx
{
    Q_OBJECT

public:
    explicit ShellSfx(QQmlEngine *engine, QObject *parent = nullptr);

protected:
    void play(Cue cue) override;

private:
    QQmlEngine *m_engine;   // owns this singleton, so it outlives it
    QPointer<QObject> m_player;
};

// InputSource from the engine's Input: the family of the last press and the Confirm button.
class ShellInputSource : public InputSource
{
    Q_OBJECT

public:
    explicit ShellInputSource(Input *input, QObject *parent = nullptr);
};
