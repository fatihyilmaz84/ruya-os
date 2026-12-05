#include "RuyaKit.h"

#include "HostHooks_p.h"

#include <QFont>
#include <QFontDatabase>
#include <QGuiApplication>
#include <QTranslator>

namespace RuyaKit {

bool loadFonts()
{
    bool ok = true;
    // The icon cuts (04 §3.7, T-157) and Inter (04 §3.2, T-145), resources of the RuyaKit module.
    for (const char *file : {"MaterialSymbolsRounded.ttf", "MaterialSymbolsRoundedFilled.ttf", "Inter-Regular.ttf",
                             "Inter-Light.ttf", "Inter-SemiBold.ttf", "Inter-Bold.ttf"}) {
        const QString path = QStringLiteral(":/qt/qml/RuyaKit/fonts/") + QLatin1String(file);
        if (QFontDatabase::addApplicationFont(path) < 0) {
            qWarning("RuyaKit: cannot load font %s", file);
            ok = false;
        }
    }
    QGuiApplication::setFont(QFont(QStringLiteral("Inter")));
    return ok;
}

bool loadTranslation(QTranslator *translator, const QString &language)
{
    return translator && translator->load(QStringLiteral("ruyakit_%1").arg(language), QStringLiteral(":/i18n"));
}

void setThemeProvider(ThemeSource::Provider provider)
{
    Hooks::provider<ThemeSource>() = std::move(provider);
}

void setSoundProvider(Sfx::Provider provider)
{
    Hooks::provider<Sfx>() = std::move(provider);
}

void setInputProvider(InputSource::Provider provider)
{
    Hooks::provider<InputSource>() = std::move(provider);
}

void setArtFetcher(const QString &scheme, ArtFetcher fetcher)
{
    const QString key = scheme.toLower();
    // Local pictures never reach a fetcher: ArtPalette reads them itself (a one-letter scheme is the drive
    // of a Windows path).
    if (key.size() < 2 || key == QLatin1String("file") || key == QLatin1String("qrc")) {
        qWarning("RuyaKit: no art fetcher can be set for the scheme \"%s\": the kit reads local pictures itself",
                 qPrintable(scheme));
        return;
    }
    auto &fetchers = Hooks::artFetchers();
    if (!fetcher) {
        fetchers.remove(key);
        return;
    }
    if (fetchers.contains(key))
        qWarning("RuyaKit: the art fetcher for \"%s\" replaces an earlier one", qPrintable(key));
    fetchers.insert(key, std::move(fetcher));
}

}
