// RuyaAppHost's conformance tests (ADR-015 A2.3, A3.2, A4; RUY-1783), in tst_ruyakit_hooks' pattern: this
// executable links the shared kit and the app host as an app does. Each case lays out a ui.json folder
// tree in a temporary directory: `ruya-a` is the app's own user's folder, `ruya-b` another profile's. A
// KitUiReader over it drives a UiThemeSource; the last case installs the host and checks that an engine's
// ThemeSource, and the Theme tokens over it, follow the file. Files are written as the shell's writer does
// (KitUiWriter): a temporary file renamed over ui.json.

#include "KitUiReader.h"
#include "RuyaAppHost.h"
#include "RuyaKit.h"
#include "UiJson.h"
#include "UiThemeSource.h"

#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QRegularExpression>
#include <QScopedPointer>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QtTest>

#include <filesystem>
#include <memory>

namespace {

// A document as the shell writes it (ui-v1), with `changes` over it; a null in `changes` removes the field.
QJsonObject document(const QJsonObject &changes = {})
{
    QJsonObject ui{{"version", 1},          {"theme", "midnight"}, {"tier", "balanced"},
                   {"uiScale", 1.5},        {"reducedMotion", true}, {"safeArea", 0.08},
                   {"language", "tr"},      {"confirmButton", "south"}, {"padFamily", "xbox"},
                   {"soundTheme", "dreamglass"}, {"uiSoundGain", 0.5}};
    for (auto it = changes.begin(); it != changes.end(); ++it) {
        if (it.value().isNull())
            ui.remove(it.key());
        else
            ui.insert(it.key(), it.value());
    }
    return ui;
}

// The kit's defaults (ThemeSource.cpp).
void verifyDefaults(const ThemeSource &t)
{
    QCOMPARE(t.theme(), QStringLiteral("dreamglass"));
    QCOMPARE(t.tier(), QStringLiteral("high"));
    QCOMPARE(t.uiScale(), 1.0);
    QCOMPARE(t.reducedMotion(), false);
    QCOMPARE(t.safeArea(), 0.05);
    QCOMPARE(t.language(), QStringLiteral("en"));
}

}

class TestAppHost : public QObject
{
    Q_OBJECT

private:
    QScopedPointer<QTemporaryDir> m_root;

    QString folder(const QString &user) const { return m_root->filePath(user); }

    // Writes `bytes` to the user's temporary file and renames it over ui.json in one step (std::filesystem
    // replaces an existing file on Windows too, as rename(2) does).
    void writeFile(const QString &user, const QByteArray &bytes)
    {
        const QString dir = folder(user);
        const QString temp = dir + QLatin1Char('/') + QLatin1String(RuyaKit::UiJson::TempName);
        QFile file(temp);
        QVERIFY(file.open(QIODevice::WriteOnly | QIODevice::Truncate));
        QCOMPARE(file.write(bytes), bytes.size());
        file.close();
        std::error_code error;
        std::filesystem::rename(QFile::encodeName(temp).toStdString(),
                                QFile::encodeName(dir + QLatin1Char('/') + QLatin1String(RuyaKit::UiJson::FileName)).toStdString(),
                                error);
        QVERIFY2(!error, error.message().c_str());
    }
    void write(const QString &user, const QJsonObject &ui) { writeFile(user, QJsonDocument(ui).toJson(QJsonDocument::Compact)); }

private slots:
    void init()
    {
        m_root.reset(new QTemporaryDir);
        QVERIFY(m_root->isValid());
        QVERIFY(QDir(m_root->path()).mkpath(QStringLiteral("ruya-a")));
        QVERIFY(QDir(m_root->path()).mkpath(QStringLiteral("ruya-b")));
    }

    // A good file: every theme field of it, and the reader watches the app's own folder only.
    void goodFile()
    {
        write(QStringLiteral("ruya-a"), document());
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        UiThemeSource theme(&reader);
        QCOMPARE(theme.theme(), QStringLiteral("midnight"));
        QCOMPARE(theme.tier(), QStringLiteral("balanced"));
        QCOMPARE(theme.uiScale(), 1.5);
        QCOMPARE(theme.reducedMotion(), true);
        QCOMPARE(theme.safeArea(), 0.08);
        QCOMPARE(theme.language(), QStringLiteral("tr"));
        QCOMPARE(reader.watched(), QStringList{folder(QStringLiteral("ruya-a"))});
        QCOMPARE(reader.state(), QStringLiteral("read"));
    }

    // A malformed file, of any kind, keeps the kit's defaults; after a good one it keeps that one's values.
    void malformed_data()
    {
        QTest::addColumn<QByteArray>("bytes");
        QTest::addColumn<QString>("state");
        QTest::newRow("not JSON") << QByteArray("{\"version\": 1, \"theme\": ") << "malformed";
        QTest::newRow("empty") << QByteArray() << "malformed";
        QTest::newRow("an array") << QByteArray("[1, \"midnight\"]") << "malformed";
        QTest::newRow("version 2") << QJsonDocument(document({{"version", 2}, {"theme", "ember"}})).toJson() << "other version";
        QTest::newRow("no version") << QJsonDocument(document({{"version", QJsonValue::Null}, {"theme", "ember"}})).toJson() << "other version";
        QTest::newRow("too large") << QJsonDocument(document({{"theme", "ember"}, {"pad", QString(KitUiReader::MaxBytes, QLatin1Char('x'))}})).toJson() << "too large";
    }
    void malformed()
    {
        QFETCH(QByteArray, bytes);
        QFETCH(QString, state);
        writeFile(QStringLiteral("ruya-a"), bytes);
        {
            KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
            UiThemeSource theme(&reader);
            QCOMPARE(reader.state(), state);
            verifyDefaults(theme);
        }
        write(QStringLiteral("ruya-a"), document());
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        UiThemeSource theme(&reader);
        QCOMPARE(theme.theme(), QStringLiteral("midnight"));
        QSignalSpy read(&reader, &KitUiReader::changed);
        writeFile(QStringLiteral("ruya-a"), bytes);
        QTRY_COMPARE(reader.state(), state);   // seen, and nothing changed
        QCOMPARE(theme.theme(), QStringLiteral("midnight"));
        QCOMPARE(read.count(), 0);
        // Then a good file with one change: the values follow it again.
        write(QStringLiteral("ruya-a"), document({{"language", "de"}}));
        QTRY_COMPARE(theme.language(), QStringLiteral("de"));
        QCOMPARE(theme.theme(), QStringLiteral("midnight"));
        QCOMPARE(theme.tier(), QStringLiteral("balanced"));
        QCOMPARE(read.count(), 1);
    }

    // Values out of range or of the wrong type: the setters clamp them, or fall back to the defaults.
    void outOfRange_data()
    {
        QTest::addColumn<QJsonObject>("changes");
        QTest::addColumn<QString>("field");
        QTest::addColumn<QVariant>("expected");
        QTest::newRow("uiScale 0") << QJsonObject{{"uiScale", 0}} << "uiScale" << QVariant(1.0);
        QTest::newRow("uiScale below 0") << QJsonObject{{"uiScale", -2}} << "uiScale" << QVariant(1.0);
        QTest::newRow("uiScale a string") << QJsonObject{{"uiScale", "2"}} << "uiScale" << QVariant(1.0);
        QTest::newRow("tier unknown") << QJsonObject{{"tier", "ultra"}} << "tier" << QVariant(QStringLiteral("high"));
        QTest::newRow("tier in capitals") << QJsonObject{{"tier", "Balanced"}} << "tier" << QVariant(QStringLiteral("high"));
        QTest::newRow("safeArea above 0.10") << QJsonObject{{"safeArea", 0.5}} << "safeArea" << QVariant(0.10);
        QTest::newRow("safeArea below 0") << QJsonObject{{"safeArea", -0.2}} << "safeArea" << QVariant(0.0);
        QTest::newRow("safeArea a bool") << QJsonObject{{"safeArea", true}} << "safeArea" << QVariant(0.05);
        QTest::newRow("theme empty") << QJsonObject{{"theme", ""}} << "theme" << QVariant(QStringLiteral("dreamglass"));
        QTest::newRow("theme a number") << QJsonObject{{"theme", 3}} << "theme" << QVariant(QStringLiteral("dreamglass"));
        QTest::newRow("language missing") << QJsonObject{{"language", QJsonValue::Null}} << "language" << QVariant(QStringLiteral("en"));
        QTest::newRow("reducedMotion a string") << QJsonObject{{"reducedMotion", "yes"}} << "reducedMotion" << QVariant(false);
    }
    void outOfRange()
    {
        QFETCH(QJsonObject, changes);
        QFETCH(QString, field);
        QFETCH(QVariant, expected);
        write(QStringLiteral("ruya-a"), document(changes));
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        UiThemeSource theme(&reader);
        const QVariant got = theme.property(field.toLatin1().constData());
        if (expected.typeId() == QMetaType::Double)
            QVERIFY2(qFuzzyCompare(got.toDouble() + 1.0, expected.toDouble() + 1.0), qPrintable(got.toString()));
        else
            QCOMPARE(got, expected);
        // The other fields are the file's.
        QVERIFY(field == QLatin1String("language") || theme.language() == QLatin1String("tr"));
        QVERIFY(field == QLatin1String("tier") || theme.tier() == QLatin1String("balanced"));
    }

    // A missing file (or folder) keeps the defaults; a file that goes away later keeps the last values.
    void missingFile()
    {
        {
            KitUiReader noFile(m_root->path(), QStringLiteral("ruya-a"));
            UiThemeSource theme(&noFile);
            QCOMPARE(noFile.state(), QStringLiteral("missing"));
            verifyDefaults(theme);
            QTest::ignoreMessage(QtWarningMsg, QRegularExpression(QStringLiteral("cannot watch .*/ruya-c: ")));
            KitUiReader noFolder(m_root->path(), QStringLiteral("ruya-c"));
            UiThemeSource other(&noFolder);
            verifyDefaults(other);
            QVERIFY(noFolder.watched().isEmpty());
        }
        write(QStringLiteral("ruya-a"), document());
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        UiThemeSource theme(&reader);
        QCOMPARE(theme.theme(), QStringLiteral("midnight"));
        QSignalSpy changed(&reader, &KitUiReader::changed);
        QVERIFY(QFile::remove(folder(QStringLiteral("ruya-a")) + QStringLiteral("/ui.json")));
        QTRY_COMPARE(reader.state(), QStringLiteral("missing"));   // seen, and nothing changed
        QCOMPARE(theme.theme(), QStringLiteral("midnight"));
        QCOMPARE(theme.uiScale(), 1.5);
        QCOMPARE(changed.count(), 0);
        // Then a new file with one change: the values follow it again.
        write(QStringLiteral("ruya-a"), document({{"uiScale", 2.0}}));
        QTRY_COMPARE(theme.uiScale(), 2.0);
        QCOMPARE(theme.theme(), QStringLiteral("midnight"));
        QCOMPARE(changed.count(), 1);
    }

    // A rename over ui.json is seen live (the folder is watched, not the file); the writer's temporary file
    // on its own is never read.
    void renameSeenLive()
    {
        write(QStringLiteral("ruya-a"), document());
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        UiThemeSource theme(&reader);
        QSignalSpy themeChanged(&theme, &ThemeSource::themeChanged);
        write(QStringLiteral("ruya-a"), document({{"theme", "ember"}}));
        QTRY_COMPARE(theme.theme(), QStringLiteral("ember"));
        QCOMPARE(themeChanged.count(), 1);
        // A second rename: the watch outlives the replaced file.
        write(QStringLiteral("ruya-a"), document({{"theme", "aurora"}}));
        QTRY_COMPARE(theme.theme(), QStringLiteral("aurora"));
        // The temporary file alone: written, never renamed. A later rename of another name proves the events
        // before it were handled; the theme never moved in between.
        themeChanged.clear();
        QFile temp(folder(QStringLiteral("ruya-a")) + QLatin1Char('/') + QLatin1String(RuyaKit::UiJson::TempName));
        QVERIFY(temp.open(QIODevice::WriteOnly | QIODevice::Truncate));
        temp.write(QJsonDocument(document({{"theme", "daylight"}})).toJson());
        temp.close();
        QFile next(folder(QStringLiteral("ruya-a")) + QStringLiteral("/next.tmp"));
        QVERIFY(next.open(QIODevice::WriteOnly));
        next.write(QJsonDocument(document({{"theme", "aurora"}, {"tier", "performance"}})).toJson());
        next.close();
        std::error_code error;
        std::filesystem::rename(QFile::encodeName(next.fileName()).toStdString(),
                                QFile::encodeName(folder(QStringLiteral("ruya-a")) + QStringLiteral("/ui.json")).toStdString(), error);
        QVERIFY(!error);
        QTRY_COMPARE(theme.tier(), QStringLiteral("performance"));
        QCOMPARE(theme.theme(), QStringLiteral("aurora"));
        QCOMPARE(themeChanged.count(), 0);
    }

    // Another profile's folder is never read: not at the start, not when it changes, and a user name that
    // would lead there (or anywhere but one folder under the directory) gives no folder at all.
    void otherProfileNeverRead()
    {
        write(QStringLiteral("ruya-b"), document({{"theme", "ember"}}));
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        UiThemeSource theme(&reader);
        verifyDefaults(theme);
        QCOMPARE(reader.folder(), folder(QStringLiteral("ruya-a")));
        QCOMPARE(reader.watched(), QStringList{folder(QStringLiteral("ruya-a"))});
        write(QStringLiteral("ruya-b"), document({{"theme", "daylight"}}));
        write(QStringLiteral("ruya-a"), document({{"tier", "performance"}}));
        QTRY_COMPARE(theme.tier(), QStringLiteral("performance"));
        QCOMPARE(theme.theme(), QStringLiteral("midnight"));

        for (const QString &user : {QStringLiteral("ruya-a/../ruya-b"), QStringLiteral("../ruya-b"), QStringLiteral(".."),
                                    QStringLiteral("."), QStringLiteral(""), QStringLiteral("ruya-a\\..\\ruya-b"),
                                    QStringLiteral(".ruya-b")}) {
            QTest::ignoreMessage(QtWarningMsg, QRegularExpression(QStringLiteral("no ui.json folder for the user ")));
            KitUiReader bad(m_root->path(), user);
            UiThemeSource badTheme(&bad);
            QVERIFY2(bad.folder().isEmpty(), qPrintable(user));
            QVERIFY2(bad.watched().isEmpty(), qPrintable(user));
            QVERIFY2(bad.state().isEmpty(), qPrintable(user));   // nothing read
            verifyDefaults(badTheme);
        }
    }

    // The process's own user: what the sandbox's passwd says for getuid() (none off Unix).
    void ownUser()
    {
#ifdef Q_OS_UNIX
        QVERIFY(!KitUiReader::ownUser().isEmpty());
        QCOMPARE(KitUiReader::ownUser(), qEnvironmentVariable("USER", KitUiReader::ownUser()));
#else
        QVERIFY(KitUiReader::ownUser().isEmpty());
#endif
    }

    // install(): an engine's ThemeSource is the app host's and follows the file live, and the Theme tokens
    // over it too (an unknown theme key shows the default theme: Themes.byKey, the one list of keys).
    void installInAnEngine()
    {
        write(QStringLiteral("ruya-a"), document());
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        RuyaAppHost::install(&reader);
        {
            QQmlEngine engine;
            engine.addImportPath(QStringLiteral(RUYAKIT_IMPORT_DIR));
            QQmlComponent component(&engine);
            component.setData("import QtQuick\nimport RuyaKit\nQtObject {\n"
                              "    readonly property string key: Theme.themeKey\n"
                              "    readonly property string theme: ThemeSource.theme\n"
                              "    readonly property real scale: Theme.uiScale\n"
                              "    readonly property real blur: Theme.blurMax\n}\n",
                              QUrl());
            std::unique_ptr<QObject> tokens(component.create());
            QVERIFY2(tokens, qPrintable(component.errorString()));
            QVERIFY(qobject_cast<UiThemeSource *>(engine.singletonInstance<ThemeSource *>("RuyaKit", "ThemeSource")));
            QCOMPARE(tokens->property("key").toString(), QStringLiteral("midnight"));
            QCOMPARE(tokens->property("scale").toReal(), 1.5);
            QCOMPARE(tokens->property("blur").toReal(), 32.0);   // balanced
            write(QStringLiteral("ruya-a"), document({{"theme", "no-such-theme"}, {"tier", "performance"}}));
            QTRY_COMPARE(tokens->property("theme").toString(), QStringLiteral("no-such-theme"));
            QTRY_COMPARE(tokens->property("key").toString(), QStringLiteral("dreamglass"));
            QCOMPARE(tokens->property("blur").toReal(), 0.0);
        }
        RuyaKit::setThemeProvider({});
    }
};

QTEST_MAIN(TestAppHost)

#include "tst_ruyaapphost.moc"
