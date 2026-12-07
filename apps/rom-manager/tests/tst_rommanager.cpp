// The ROM Manager's Qt Quick tests (RUY-1408): the app's static QML module linked in, RuyaKit and RuyaPlatform
// loaded from the kit's build folder (the import path, as the runtime extension's /app/ruyaos/qml), the mock
// backends (RUYA_SERVICES=mock). It sets up as main.cpp does (the kit's fonts, a LanguageLoader for the app's
// catalogue that follows ThemeSource.language) and, as a test runner, adds RuyaKitTestSupport's `windowGuard`,
// `shotsDir` (RUYA_SHOTS_DIR, `dev.ps1 shots`) and `hooks`: a test ThemeSource provider whose language a test
// sets (QML cannot write the adapter; shell/kit/tests/tst_ruyakit_hooks.cpp does the same for the kit).
// Each tst_*.qml gets a fresh engine, so fresh singletons and an unregistered Lifecycle connection.

#include "RuyaKit.h"
#include "WindowGuard.h"

#include <QQmlContext>
#include <QQmlEngine>
#include <QtQml/qqmlextensionplugin.h>
#include <QtQuickTest>

Q_IMPORT_QML_PLUGIN(RomManagerPlugin)

// The provider's subclass: the setter a host's provider calls, public here for the test.
class TestThemeSource : public ThemeSource
{
    Q_OBJECT

public:
    TestThemeSource() = default;
    using ThemeSource::setLanguage;
};

// What the QML test reaches as `hooks`: the engine's ThemeSource, the test provider's.
class Hooks : public QObject
{
    Q_OBJECT

public:
    explicit Hooks(QQmlEngine *engine)
        : QObject(engine)
        , m_engine(engine)
    {
    }

    // The UI language ("en", "tr"), as the app host's ui.json will set it (Kit-3).
    Q_INVOKABLE void setLanguage(const QString &language)
    {
        if (auto *theme = qobject_cast<TestThemeSource *>(m_engine->singletonInstance<ThemeSource *>("RuyaKit", "ThemeSource")))
            theme->setLanguage(language);
    }

private:
    QQmlEngine *m_engine;
};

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
            RuyaKit::setThemeProvider([](QQmlEngine *) -> ThemeSource * { return new TestThemeSource; });
        }
        engine->addImportPath(QStringLiteral(RUYAKIT_IMPORT_DIR));
        engine->rootContext()->setContextProperty(QStringLiteral("hooks"), new Hooks(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("windowGuard"), new WindowGuard(engine));
        engine->rootContext()->setContextProperty(QStringLiteral("shotsDir"), qEnvironmentVariable("RUYA_SHOTS_DIR"));
        auto *language = new LanguageLoader(QStringLiteral("rommanager"), engine);
        language->follow(engine);
    }
};

QUICK_TEST_MAIN_WITH_SETUP(rommanager, Setup)

#include "tst_rommanager.moc"
