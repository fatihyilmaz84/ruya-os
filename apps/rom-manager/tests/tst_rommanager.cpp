// The ROM Manager's Qt Quick tests (RUY-1408): the app's static QML module linked in, RuyaKit and RuyaPlatform
// loaded from the kit's build folder (the import path, as the runtime extension's /app/ruyaos/qml), the mock
// backends (RUYA_SERVICES=mock). It sets up as main.cpp does (the kit's fonts, a LanguageLoader for the app's
// catalogue that follows ThemeSource.language) and, as a test runner, adds RuyaKitTestSupport's `windowGuard`,
// `shotsDir` (RUYA_SHOTS_DIR, `dev.ps1 shots`), `keySender` (a held key's auto-repeats) and `hooks`: the test ThemeSource provider and the setters of
// its values (QML cannot write the adapter; RuyaKitTestSupport's ThemeHooks, one copy with the kit's runner).
// Each tst_*.qml gets a fresh engine, so fresh singletons and an unregistered Lifecycle connection.

#include "KeySender.h"
#include "RuyaKit.h"
#include "ThemeHooks.h"
#include "WindowGuard.h"

#include <QQmlContext>
#include <QQmlEngine>
#include <QtQml/qqmlextensionplugin.h>
#include <QtQuickTest>

Q_IMPORT_QML_PLUGIN(RomManagerPlugin)

class Setup : public QObject
{
    Q_OBJECT

public:
    Setup() { qputenv("RUYA_SERVICES", "mock"); }

public slots:
    void qmlEngineAvailable(QQmlEngine *engine)
    {
        // Once, before the first engine reads Theme (Setup is made before the QGuiApplication exists).
        static bool ready = false;
        if (!ready) {
            ready = true;
            RuyaKit::loadFonts();
            RuyaKit::setThemeProvider(&ThemeHooks::provide);
        }
        engine->addImportPath(QStringLiteral(RUYAKIT_IMPORT_DIR));
        engine->rootContext()->setContextProperty(QStringLiteral("hooks"), new ThemeHooks(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("windowGuard"), new WindowGuard(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("keySender"), new KeySender(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("shotsDir"), qEnvironmentVariable("RUYA_SHOTS_DIR"));
        auto *language = new LanguageLoader(QStringLiteral("rommanager"), engine);
        language->follow(engine);
    }
};

QUICK_TEST_MAIN_WITH_SETUP(rommanager, Setup)

#include "tst_rommanager.moc"
