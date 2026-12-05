#include "ShellKit.h"

#include "DeviceSettings.h"
#include "Display.h"
#include "Input.h"
#include "RuyaKit.h"

#include <QNetworkAccessManager>
#include <QNetworkDiskCache>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QStandardPaths>

#include <map>
#include <memory>

ShellThemeSource::ShellThemeSource(DeviceSettings *settings, DisplayControl *display, QObject *parent)
    : ThemeSource(parent)
{
    if (settings) {
        auto theme = [this, settings] { setTheme(settings->theme()); };
        auto tier = [this, settings] { setTier(settings->effectsQuality()); };
        auto reduced = [this, settings] { setReducedMotion(settings->reducedMotion()); };
        auto safeArea = [this, settings] { setSafeArea(settings->overscan()); };
        auto language = [this, settings] { setLanguage(settings->language()); };
        theme(); tier(); reduced(); safeArea(); language();
        connect(settings, &DeviceSettings::themeChanged, this, theme);
        connect(settings, &DeviceSettings::effectsQualityChanged, this, tier);
        connect(settings, &DeviceSettings::reducedMotionChanged, this, reduced);
        connect(settings, &DeviceSettings::overscanChanged, this, safeArea);
        connect(settings, &DeviceSettings::languageChanged, this, language);
    }
    if (display) {
        auto scale = [this, display] { setUiScale(display->uiScaleFactor()); };
        scale();
        connect(display, &DisplayControl::uiScaleChanged, this, scale);
    }
}

ShellSfx::ShellSfx(QQmlEngine *engine, QObject *parent)
    : Sfx(parent)
    , m_engine(engine)
{
}

void ShellSfx::play(Cue cue)
{
    // SoundPlayer's function for each cue, in Sfx::Cue's order.
    static const char *const functions[] = {"navigate", "select", "back", "error", "open", "close",
                                            "page", "warning", "notification", "volume", "toggleOn", "toggleOff"};
    static_assert(sizeof(functions) / sizeof(functions[0]) == int(Cue::ToggleOff) + 1, "one function per cue");
    // On the first cue, not at construction: SoundPlayer reads Audio, DeviceSettings and SoundThemes,
    // which an engine that never plays a sound should not create.
    if (!m_player)
        m_player = m_engine->singletonInstance<QObject *>("RuyaShell", "SoundPlayer");
    if (!m_player || !QMetaObject::invokeMethod(m_player, functions[int(cue)]))
        qWarning("ruya-shell: SoundPlayer cannot play the %s cue", functions[int(cue)]);
}

ShellInputSource::ShellInputSource(Input *input, QObject *parent)
    : InputSource(parent)
{
    if (!input)
        return;
    auto family = [this, input] { setActiveFamily(input->activeFamily()); };
    auto confirm = [this, input] { setConfirmButton(input->confirmButton()); };
    family(); confirm();
    connect(input, &Input::activeInputChanged, this, family);
    connect(input, &Input::confirmButtonChanged, this, confirm);
}

ShellNetworkFactory::ShellNetworkFactory(const QString &cacheDir)
    : m_dir(cacheDir)
{
}

QNetworkAccessManager *ShellNetworkFactory::create(QObject *parent)
{
    auto *nam = new QNetworkAccessManager(parent);
    auto *cache = new QNetworkDiskCache(nam);
    cache->setCacheDirectory(m_dir);
    cache->setMaximumCacheSize(MaxCacheBytes);
    nam->setCache(cache);   // the manager owns it
    return nam;
}

QString ShellNetworkFactory::defaultCacheDir()
{
    return QStandardPaths::writableLocation(QStandardPaths::CacheLocation) + QStringLiteral("/art");
}

namespace ShellArtFetcher {

namespace {

// One GET of `url`: from the disk cache only (`fromCache`), else from the network (a fresh cached copy is still
// served from the cache). A cache miss or a cache error goes on to the network.
void get(QNetworkAccessManager *nam, const QUrl &url, QObject *context, bool fromCache,
         std::function<void(QByteArray)> done)
{
    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setAttribute(QNetworkRequest::CacheLoadControlAttribute,
                         fromCache ? QNetworkRequest::AlwaysCache : QNetworkRequest::PreferNetwork);
    request.setTransferTimeout(DownloadTimeoutMs);   // a stalled server ends as a failure, not a source pending for ever
    QNetworkReply *reply = nam->get(request);
    reply->setParent(context);   // the kit's context ends the request when the picture is no longer wanted
    QObject::connect(reply, &QNetworkReply::downloadProgress, reply, [reply](qint64 got, qint64) {
        if (got > MaxDownloadBytes)
            reply->abort();
    });
    QObject::connect(reply, &QNetworkReply::finished, reply, [nam, url, context, fromCache, reply, done] {
        reply->deleteLater();
        if (reply->error() == QNetworkReply::NoError)
            done(reply->readAll());
        else if (fromCache)
            get(nam, url, context, false, done);
        else
            done(QByteArray());
    });
}

}

void fetch(QQmlEngine *engine, const QUrl &url, QObject *context, std::function<void(QByteArray)> done)
{
    QNetworkAccessManager *nam = engine ? engine->networkAccessManager() : nullptr;
    if (!nam) {
        done(QByteArray());
        return;
    }
    // The picture's Image has usually loaded it already (AppArt and the top bar ask once it is Ready): read
    // those bytes from the disk cache (ShellNetworkFactory) whatever their freshness, the network only on a
    // miss. (PreferCache would not do it: Qt's http backend revalidates a stale entry under it as under
    // PreferNetwork. An entry the server marked no-cache or must-revalidate Qt never serves from the cache.)
    get(nam, url, context, true, std::move(done));
}

}

namespace ShellKit {

void install()
{
    RuyaKit::setThemeProvider([](QQmlEngine *engine) -> ThemeSource * {
        return new ShellThemeSource(engine->singletonInstance<DeviceSettings *>("RuyaShell", "DeviceSettings"),
                                    engine->singletonInstance<DisplayControl *>("RuyaShell", "Display"));
    });
    RuyaKit::setSoundProvider([](QQmlEngine *engine) -> Sfx * { return new ShellSfx(engine); });
    RuyaKit::setInputProvider([](QQmlEngine *engine) -> InputSource * {
        return new ShellInputSource(engine->singletonInstance<Input *>("RuyaShell", "Input"));
    });
    RuyaKit::setArtFetcher(QStringLiteral("http"), ShellArtFetcher::fetch);
    RuyaKit::setArtFetcher(QStringLiteral("https"), ShellArtFetcher::fetch);
}

void setUpEngine(QQmlEngine *engine, const QString &cacheDir)
{
    // One factory per directory for the process: an engine does not own its factory, and it must outlive the
    // engine. GUI thread only (engines are made there).
    static std::map<QString, std::unique_ptr<ShellNetworkFactory>> factories;
    std::unique_ptr<ShellNetworkFactory> &factory = factories[cacheDir];
    if (!factory)
        factory = std::make_unique<ShellNetworkFactory>(cacheDir);
    engine->setNetworkAccessManagerFactory(factory.get());
}

}
