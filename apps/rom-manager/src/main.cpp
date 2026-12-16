// The ROM Manager's host (org.ruyaos.RomManager, ADR-015 A1, RUY-1408): a thin C++ main around the QML
// module RomManager. RuyaKit and RuyaPlatform come from the import path (QML_IMPORT_PATH; in the Flatpak
// /app/ruyaos/qml, ADR-015 A2.2), never from this binary. The Platform1 bindings pick their transport from
// RUYA_SERVICES (the system bus on Linux, the mock elsewhere; ServicesChoice.h). The kit's app host
// (RuyaAppHost::install(), ADR-015 A4) fills the kit's hooks from what the console publishes for apps.

#include "RuyaAppHost.h"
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
    // The app host's providers before the first engine: the console's theme, tier, UI size, motion, safe area
    // and language from ui.json, live (the language below follows it).
    RuyaAppHost::install();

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
