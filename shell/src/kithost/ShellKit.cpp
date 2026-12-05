#include "ShellKit.h"

#include "DeviceSettings.h"
#include "Display.h"
#include "Input.h"
#include "RuyaKit.h"

#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>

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

namespace ShellArtFetcher {

void fetch(QQmlEngine *engine, const QUrl &url, QObject *context, std::function<void(QByteArray)> done)
{
    QNetworkAccessManager *nam = engine ? engine->networkAccessManager() : nullptr;
    if (!nam) {
        done(QByteArray());
        return;
    }
    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setTransferTimeout(DownloadTimeoutMs);   // a stalled server ends as a failure, not a source pending for ever
    QNetworkReply *reply = nam->get(request);
    reply->setParent(context);   // the kit's context ends the request when the picture is no longer wanted
    QObject::connect(reply, &QNetworkReply::downloadProgress, reply, [reply](qint64 got, qint64) {
        if (got > MaxDownloadBytes)
            reply->abort();
    });
    QObject::connect(reply, &QNetworkReply::finished, reply, [reply, done] {
        reply->deleteLater();
        done(reply->error() == QNetworkReply::NoError ? reply->readAll() : QByteArray());
    });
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

}
