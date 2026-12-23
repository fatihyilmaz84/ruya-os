// The app host as an app gets it (RUY-2200): this runner links the built library (libruyaapphost.so,
// ruyaapphost.dll) and includes its one public header, so it fails when the library does not load, does not export
// install(), or installs nothing. What the providers do is tst_ruyaapphost's, which runs on the same sources as
// objects because the library exports none of its classes; hence the class names as text here.
#include "InputSource.h"
#include "RuyaAppHost.h"
#include "Sfx.h"
#include "ThemeSource.h"

#include <QFile>
#include <QMetaObject>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QTemporaryDir>
#include <QtTest>

#include <memory>

class TestAppHostLibrary : public QObject
{
    Q_OBJECT

private slots:
    void installFillsTheKitsHooks()
    {
        QTemporaryDir runtime;          // no sound server in it: the cues are silent on every host
        QVERIFY(runtime.isValid());
        qunsetenv("PULSE_SERVER");
        qputenv("XDG_RUNTIME_DIR", QFile::encodeName(runtime.path()));

        RuyaAppHost::install();
        QQmlEngine engine;
        engine.addImportPath(QStringLiteral(RUYAKIT_IMPORT_DIR));
        QQmlComponent component(&engine);
        component.setData("import QtQuick\nimport RuyaKit\nQtObject {\n"
                          "    readonly property string theme: Theme.themeKey\n"
                          "    readonly property string family: InputSource.activeFamily\n"
                          "    function cue() { Sfx.select(); return true }\n}\n",
                          QUrl());
        const std::unique_ptr<QObject> app(component.create());
        QVERIFY2(app, qPrintable(component.errorString()));
        QVERIFY(!app->property("theme").toString().isEmpty());

        const auto provider = [&engine](auto *none, const char *singleton) {
            auto *made = engine.singletonInstance<decltype(none)>("RuyaKit", singleton);
            return made ? QByteArray(made->metaObject()->className()) : QByteArray();
        };
        QCOMPARE(provider(static_cast<ThemeSource *>(nullptr), "ThemeSource"), QByteArray("UiThemeSource"));
        QCOMPARE(provider(static_cast<InputSource *>(nullptr), "InputSource"), QByteArray("UiInputSource"));
        QCOMPARE(provider(static_cast<Sfx *>(nullptr), "Sfx"), QByteArray("AppSfx"));

        QVariant played;                // a cue goes through the library, silent here
        QVERIFY(QMetaObject::invokeMethod(app.get(), "cue", Q_RETURN_ARG(QVariant, played)));
        QVERIFY(played.toBool());
    }
};

QTEST_MAIN(TestAppHostLibrary)
#include "tst_apphost_library.moc"
