// The ROM Manager's host (org.ruyaos.RomManager, ADR-015 A1, RUY-1408): a thin C++ main around the QML
// module RomManager. RuyaKit and RuyaPlatform come from the import path (QML_IMPORT_PATH; in the Flatpak
// /app/ruyaos/qml, ADR-015 A2.2), never from this binary. The Platform1 bindings pick their transport from
// RUYA_SERVICES (the system bus on Linux, the mock elsewhere; ServicesChoice.h).
//
// Not here yet: the app host of Kit-3 (RUY-1406, RuyaKit::installAppHost(): the ui.json theme, the evdev
// pads, the sound player). Until then the kit's defaults hold: ThemeSource's theme and language "en", the
// safe area 0.05, silent Sfx. On the console this app is unverified until then.

#include "RuyaKit.h"

#include <QCommandLineParser>
#include <QCoreApplication>
#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QtQml/qqmlextensionplugin.h>

Q_IMPORT_QML_PLUGIN(RomManagerPlugin)

int main(int argc, char *argv[])
{
    QGuiApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("rom-manager"));
    app.setOrganizationDomain(QStringLiteral("ruyaos.org"));
    // The compositor knows a window's app by this id; without it the app id is empty (ADR-015 A2.6).
    QGuiApplication::setDesktopFileName(QStringLiteral("org.ruyaos.RomManager"));

    // Inter and the icon cuts before the engine draws any text (04 §3.2, §3.7).
    RuyaKit::loadFonts();

    QCommandLineParser parser;
    parser.addHelpOption();
    const QCommandLineOption windowed(QStringLiteral("windowed"),
                                      QStringLiteral("Run in a window instead of fullscreen (development)."));
    parser.addOption(windowed);
    parser.process(app);

    // The UI language: the app's catalogue and the kit's, following ThemeSource.language (RUY-1568).
    LanguageLoader language(QStringLiteral("rommanager"));

    QQmlApplicationEngine engine;
    QObject::connect(
        &engine, &QQmlApplicationEngine::objectCreationFailed, &app,
        [] { QCoreApplication::exit(1); }, Qt::QueuedConnection);
    engine.setInitialProperties({{QStringLiteral("windowed"), parser.isSet(windowed)}});
    engine.loadFromModule("RomManager", "RomManagerWindow");
    if (engine.rootObjects().isEmpty())
        return 1;
    language.follow(&engine);

    return app.exec();
}
