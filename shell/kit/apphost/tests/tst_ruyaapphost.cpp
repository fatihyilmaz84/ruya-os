// RuyaAppHost's conformance tests (ADR-015 A2.3, A3.2, A4; RUY-1783), in tst_ruyakit_hooks' pattern: this
// executable links the shared kit as an app does and the app host's own objects, since the library exports only
// RuyaAppHost::install() (RUY-2200). Each case lays out a ui.json folder
// tree in a temporary directory: `ruya-a` is the app's own user's folder, `ruya-b` another profile's. A
// KitUiReader over it drives a UiThemeSource; the last case installs the host and checks that an engine's
// ThemeSource, and the Theme tokens over it, follow the file. Files are written as the shell's writer does
// (KitUiWriter): a temporary file renamed over ui.json.

#include "AppSfx.h"
#include "CuePlayer.h"
#include "FakePadIo.h"
#include "KitUiReader.h"
#include "PadKeys.h"
#include "RuyaAppHost.h"
#include "RuyaAppHost_p.h"
#include "RuyaKit.h"
#include "UiInputSource.h"
#include "UiJson.h"
#include "UiThemeSource.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QKeyEvent>
#include <QMetaEnum>
#include <QMutex>
#include <QQmlComponent>
#include <QQmlEngine>
#include <QRegularExpression>
#include <QScopedPointer>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QThread>
#include <QTimer>
#include <QWindow>
#include <QtTest>

#include <atomic>
#include <filesystem>
#include <memory>

namespace {

// A document as the shell writes it (ui-v1), with `changes` over it; a null in `changes` removes the field.
QJsonObject document(const QJsonObject &changes = {})
{
    QJsonObject ui{{"version", 1},          {"theme", "midnight"}, {"tier", "balanced"},
                   {"uiScale", 1.5},        {"reducedMotion", true}, {"safeArea", 0.08},
                   {"language", "tr"},      {"confirmButton", "south"}, {"padFamily", "xbox"},
                   {"pad1Confirm", "south"}, {"soundTheme", "dreamglass"}, {"uiSoundGain", 0.5}};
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

// The log lines of the cue player and the threads that wrote them.
QMutex complaintsLock;
QStringList complaints;
QList<QThread *> complaintThreads;
QtMessageHandler handlerBefore = nullptr;
void complaint(QtMsgType, const QMessageLogContext &, const QString &text)
{
    const QMutexLocker guard(&complaintsLock);
    complaints.append(text);
    complaintThreads.append(QThread::currentThread());
}

// The kernel's codes the pad tests send (linux/input-event-codes.h).
constexpr int EvKey = FakePadIo::EvKey;
constexpr int BtnSouth = 0x130;
constexpr int BtnEast = 0x131;
constexpr int BtnStart = 0x13b;
constexpr int BtnMode = 0x13c;
constexpr int DpadDown = 0x221;
constexpr int DpadRight = 0x223;
const QString Pad1 = QStringLiteral("/dev/input/event5");

// A CuePlayer that records what AppSfx asks of it: the files preloaded, and each play as "<file name> <gain>".
class RecordingPlayer : public CuePlayer
{
public:
    QStringList preloaded;
    QStringList played;

    void preload(const QUrl &file) override { preloaded.append(file.fileName()); }
    void play(const QUrl &file, qreal gain) override { played.append(file.fileName() + QLatin1Char(' ') + QString::number(gain)); }
};

// Sets (or, with a null value, unsets) an environment variable for a scope, and puts the old value back.
class ScopedEnv
{
public:
    ScopedEnv(const char *name, const QByteArray &value)
        : m_name(name), m_had(qEnvironmentVariableIsSet(name)), m_old(qgetenv(name))
    {
        if (value.isNull())
            qunsetenv(name);
        else
            qputenv(name, value);
    }
    ~ScopedEnv()
    {
        if (m_had)
            qputenv(m_name, m_old);
        else
            qunsetenv(m_name);
    }

private:
    const char *m_name;
    bool m_had;
    QByteArray m_old;
};

// The messages logged while it lives (one at a time).
class LogCapture
{
public:
    LogCapture() { s_lines = &lines; m_old = qInstallMessageHandler(handler); }
    ~LogCapture() { qInstallMessageHandler(m_old); s_lines = nullptr; }
    QStringList lines;

private:
    static void handler(QtMsgType, const QMessageLogContext &, const QString &message)
    {
        if (s_lines)
            s_lines->append(message);
    }
    static inline QStringList *s_lines = nullptr;
    QtMessageHandler m_old;
};

// A theme folder: a theme.json whose `cues` are `cues`, and an empty file for each name in `files`.
void writeTheme(const QString &folder, const QJsonObject &cues, const QStringList &files)
{
    QVERIFY(QDir().mkpath(folder));
    QFile json(folder + QStringLiteral("/theme.json"));
    QVERIFY(json.open(QIODevice::WriteOnly));
    json.write(QJsonDocument(QJsonObject{{"name", "t"}, {"cues", cues}}).toJson());
    for (const QString &name : files) {
        QFile f(folder + QLatin1Char('/') + name);
        QVERIFY(f.open(QIODevice::WriteOnly));
    }
}

// A window that logs the key events it gets: "+Down" a press, "-Down" a release, "r" after an auto-repeat.
class KeyLog : public QWindow
{
public:
    QStringList keys;

protected:
    bool event(QEvent *e) override
    {
        if (e->type() == QEvent::KeyPress || e->type() == QEvent::KeyRelease) {
            const auto *key = static_cast<QKeyEvent *>(e);
            static const QHash<int, QString> names{{Qt::Key_Return, "Return"}, {Qt::Key_Escape, "Escape"},
                                                   {Qt::Key_Menu, "Menu"},     {Qt::Key_HomePage, "HomePage"},
                                                   {Qt::Key_Down, "Down"},     {Qt::Key_Right, "Right"}};
            keys.append((e->type() == QEvent::KeyPress ? QStringLiteral("+") : QStringLiteral("-"))
                        + names.value(key->key(), QString::number(key->key())) + (key->isAutoRepeat() ? "r" : ""));
            return true;
        }
        return QWindow::event(e);
    }
};

// A window shown and active (the focus window), or null.
std::unique_ptr<KeyLog> activeWindow()
{
    auto window = std::make_unique<KeyLog>();
    window->resize(64, 64);
    window->show();
    window->requestActivate();
    if (!QTest::qWaitForWindowActive(window.get()))
        return nullptr;
    return window;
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

    // A change of the colour theme logs one line, a document with the same theme none (vm-kit-check.sh reads it).
    void themeChangeLogsOneLine()
    {
        write(QStringLiteral("ruya-a"), document());
        LogCapture log;
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        UiThemeSource theme(&reader);
        write(QStringLiteral("ruya-a"), document({{"tier", "high"}}));
        QTRY_COMPARE(theme.tier(), QStringLiteral("high"));
        write(QStringLiteral("ruya-a"), document({{"theme", "sunset"}}));
        QTRY_COMPARE(theme.theme(), QStringLiteral("sunset"));
        QCOMPARE(log.lines.filter(QStringLiteral("ruya-apphost: theme")),
                 (QStringList{"ruya-apphost: theme midnight", "ruya-apphost: theme sunset"}));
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
        // ui-v1's bounds (RUY-1803; UiJson.h, the one rule the schema states too): ignored when outside, kept at the edge.
        const QString longest(RuyaKit::UiJson::MaxLanguageLength, QLatin1Char('a'));
        const QString longestTheme(RuyaKit::UiJson::MaxThemeLength, QLatin1Char('t'));
        QTest::newRow("uiScale above the maximum") << QJsonObject{{"uiScale", RuyaKit::UiJson::MaxUiScale + 0.5}} << "uiScale" << QVariant(1.0);
        QTest::newRow("uiScale huge") << QJsonObject{{"uiScale", 1e300}} << "uiScale" << QVariant(1.0);
        QTest::newRow("uiScale at the maximum") << QJsonObject{{"uiScale", RuyaKit::UiJson::MaxUiScale}} << "uiScale" << QVariant(RuyaKit::UiJson::MaxUiScale);
        QTest::newRow("language with a space") << QJsonObject{{"language", "en us"}} << "language" << QVariant(QStringLiteral("en"));
        QTest::newRow("language with a slash") << QJsonObject{{"language", "../tr"}} << "language" << QVariant(QStringLiteral("en"));
        QTest::newRow("language with an underscore") << QJsonObject{{"language", "tr_TR"}} << "language" << QVariant(QStringLiteral("en"));
        QTest::newRow("language not ASCII") << QJsonObject{{"language", QStringLiteral("türk")}} << "language" << QVariant(QStringLiteral("en"));
        QTest::newRow("language too long") << QJsonObject{{"language", longest + QLatin1Char('a')}} << "language" << QVariant(QStringLiteral("en"));
        QTest::newRow("language at the length cap") << QJsonObject{{"language", longest}} << "language" << QVariant(longest);
        QTest::newRow("language a tag") << QJsonObject{{"language", "zh-Hant-TW"}} << "language" << QVariant(QStringLiteral("zh-Hant-TW"));
        QTest::newRow("theme too long") << QJsonObject{{"theme", longestTheme + QLatin1Char('t')}} << "theme" << QVariant(QStringLiteral("dreamglass"));
        QTest::newRow("theme at the length cap") << QJsonObject{{"theme", longestTheme}} << "theme" << QVariant(longestTheme);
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

    // The InputSource provider follows the same reader: the glyphs' family and Confirm mode, live; an unknown
    // mode is "family", and with no file both are the kit's defaults.
    void inputSourceFollowsTheReader()
    {
        write(QStringLiteral("ruya-a"), document({{"padFamily", "playstation"}, {"confirmButton", "east"}}));
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        UiInputSource input(&reader);
        QCOMPARE(input.activeFamily(), QStringLiteral("playstation"));
        QCOMPARE(input.confirmButton(), QStringLiteral("east"));
        write(QStringLiteral("ruya-a"), document({{"padFamily", "nintendo"}, {"confirmButton", "sideways"}}));
        QTRY_COMPARE(input.activeFamily(), QStringLiteral("nintendo"));
        QCOMPARE(input.confirmButton(), QStringLiteral("family"));
        write(QStringLiteral("ruya-a"), document({{"padFamily", "keyboard"}, {"confirmButton", "south"}}));
        QTRY_COMPARE(input.confirmButton(), QStringLiteral("south"));
        QCOMPARE(input.activeFamily(), QStringLiteral("keyboard"));

        KitUiReader none(m_root->path(), QStringLiteral("ruya-b"));   // no file
        UiInputSource defaults(&none);
        QCOMPARE(defaults.activeFamily(), QString());
        QCOMPARE(defaults.confirmButton(), QStringLiteral("family"));
    }

    // The app's pad: south confirms until ui.json's pad1Confirm says east, then east does; the other goes back.
    void padAcceptFollowsPad1Confirm()
    {
        write(QStringLiteral("ruya-a"), document({{"pad1Confirm", "south"}}));
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        FakePadIo io;
        io.addNode(Pad1, "ruya-input/pad1");
        PadKeys pad(&reader, &io);
        pad.start();
        const auto window = activeWindow();
        QVERIFY(window);
        for (int code : {BtnSouth, BtnEast}) {
            io.send(Pad1, EvKey, code, 1);
            io.send(Pad1, EvKey, code, 0);
        }
        QCOMPARE(window->keys, (QStringList{"+Return", "-Return", "+Escape", "-Escape"}));

        window->keys.clear();
        write(QStringLiteral("ruya-a"), document({{"pad1Confirm", "east"}}));
        QTRY_COMPARE(reader.values().value("pad1Confirm").toString(), QStringLiteral("east"));
        for (int code : {BtnEast, BtnSouth}) {
            io.send(Pad1, EvKey, code, 1);
            io.send(Pad1, EvKey, code, 0);
        }
        QCOMPARE(window->keys, (QStringList{"+Return", "-Return", "+Escape", "-Escape"}));

        window->keys.clear();   // no seat-1 pad ("" ): south, the virtual pad's position
        write(QStringLiteral("ruya-a"), document({{"pad1Confirm", ""}}));
        QTRY_COMPARE(reader.values().value("pad1Confirm").toString(), QString());
        io.send(Pad1, EvKey, BtnSouth, 1);
        QCOMPARE(window->keys, QStringList{"+Return"});
    }

    // Guide is the shell's in an app: BTN_MODE gives nothing (ruya-inputd sends KEY_HOMEPAGE to the compositor).
    void padGuideGivesNothing()
    {
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        FakePadIo io;
        io.addNode(Pad1, "ruya-input/pad1");
        PadKeys pad(&reader, &io);
        pad.start();
        const auto window = activeWindow();
        QVERIFY(window);
        io.send(Pad1, EvKey, BtnMode, 1);
        io.send(Pad1, EvKey, BtnMode, 0);
        io.send(Pad1, EvKey, BtnStart, 1);
        QCOMPARE(window->keys, QStringList{"+Menu"});
    }

    // A held key repeats as under the console's Wayland compositor: Qt's QWaylandKeyboard defaults (400 ms,
    // 40 a second), each repeat a release and a press marked auto-repeat; the last key pressed only.
    void padRepeatsTheLastKeyLikeWayland()
    {
        QCOMPARE(PadKeys::RepeatDelayMs, 400);
        QCOMPARE(PadKeys::RepeatIntervalMs, 25);
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        FakePadIo io;
        io.addNode(Pad1, "ruya-input/pad1");
        PadKeys pad(&reader, &io);
        pad.start();
        const auto window = activeWindow();
        QVERIFY(window);

        io.send(Pad1, EvKey, DpadDown, 1);
        QCOMPARE(window->keys, QStringList{"+Down"});
        QCOMPARE(pad.repeatingKey(), int(Qt::Key_Down));
        QTRY_VERIFY(window->keys.count(QStringLiteral("+Downr")) >= 3);
        for (qsizetype i = 1; i + 1 < window->keys.size(); i += 2)
            QCOMPARE(window->keys.mid(i, 2), (QStringList{"-Downr", "+Downr"}));

        // A second key held: it repeats, the first no longer does.
        io.send(Pad1, EvKey, DpadRight, 1);
        const qsizetype rightAt = window->keys.indexOf(QStringLiteral("+Right"));
        QVERIFY(rightAt > 0);
        QCOMPARE(pad.repeatingKey(), int(Qt::Key_Right));
        QTRY_VERIFY(window->keys.count(QStringLiteral("+Rightr")) >= 2);
        QVERIFY(!window->keys.mid(rightAt).contains(QStringLiteral("+Downr")));
        // The first key's release does not stop the second's repeat.
        io.send(Pad1, EvKey, DpadDown, 0);
        const qsizetype downUp = window->keys.indexOf(QStringLiteral("-Down"));
        QVERIFY(downUp > rightAt);
        QTRY_VERIFY(window->keys.mid(downUp).count(QStringLiteral("+Rightr")) >= 2);
        // Its own release does.
        io.send(Pad1, EvKey, DpadRight, 0);
        QCOMPARE(window->keys.last(), QStringLiteral("-Right"));
        QCOMPARE(pad.repeatingKey(), 0);
    }

    // Two pad1 nodes: the held key goes up, the repeat stops, one log line.
    void padTwoPad1NodesReleaseHeldKeys()
    {
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        FakePadIo io;
        io.addNode(Pad1, "ruya-input/pad1");
        PadKeys pad(&reader, &io);
        pad.start();
        const auto window = activeWindow();
        QVERIFY(window);
        io.send(Pad1, EvKey, DpadDown, 1);
        QCOMPARE(pad.repeatingKey(), int(Qt::Key_Down));
        QTest::ignoreMessage(QtWarningMsg, "ruya-apphost: two ruya-input/pad1 nodes; reading none");
        io.addNode(QStringLiteral("/dev/input/event9"), "ruya-input/pad1");
        io.folderChanged();
        QCOMPARE(window->keys.last(), QStringLiteral("-Down"));
        QCOMPARE(pad.repeatingKey(), 0);
        QCOMPARE(io.openCount(), 0);
    }

    // The focus moves to another window (the app is deactivated): the held key goes up in the window that got
    // its press, the repeat stops, and the button still down gives nothing until it is pressed again.
    void padReleasesOnDeactivate()
    {
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        FakePadIo io;
        io.addNode(Pad1, "ruya-input/pad1");
        PadKeys pad(&reader, &io);
        pad.start();
        const auto first = activeWindow();
        QVERIFY(first);
        io.send(Pad1, EvKey, DpadDown, 1);
        QCOMPARE(first->keys, QStringList{"+Down"});
        const auto second = activeWindow();
        QVERIFY(second);
        QCOMPARE(first->keys, (QStringList{"+Down", "-Down"}));
        QCOMPARE(pad.repeatingKey(), 0);
        io.send(Pad1, EvKey, DpadDown, 0);
        QCOMPARE(first->keys, (QStringList{"+Down", "-Down"}));
        QCOMPARE(second->keys, QStringList{});
        io.send(Pad1, EvKey, DpadDown, 1);
        QCOMPARE(second->keys, QStringList{"+Down"});
    }

    // No focus window: the key is dropped (no repeat, and its release is not sent later either).
    void padDropsKeysWithoutAFocusWindow()
    {
        QTRY_VERIFY(!QGuiApplication::focusWindow());
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        FakePadIo io;
        io.addNode(Pad1, "ruya-input/pad1");
        PadKeys pad(&reader, &io);
        pad.start();
        io.send(Pad1, EvKey, DpadDown, 1);
        QCOMPARE(pad.repeatingKey(), 0);
        const auto window = activeWindow();
        QVERIFY(window);
        io.send(Pad1, EvKey, DpadDown, 0);
        QCOMPARE(window->keys, QStringList{});
        io.send(Pad1, EvKey, DpadDown, 1);
        QCOMPARE(window->keys, QStringList{"+Down"});
    }

    // AppSfx plays each cue's file of the bundled theme through the player, at the cue's base gain times
    // uiSoundGain (live, clamped, missing = 1); a product of 0 plays nothing; every cue is preloaded once.
    void sfxPlaysTheCueAtItsGain()
    {
        const ScopedEnv dry("RUYA_SOUNDS_DRY", QByteArray());
        write(QStringLiteral("ruya-a"), document({{"uiSoundGain", 0.5}}));
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        RecordingPlayer player;
        AppSfx sfx(&reader, &player, QStringLiteral(RUYA_SOUND_SOURCE));
        QCOMPARE(player.preloaded.size(), int(Sfx::Cue::ToggleOff) + 1);
        QVERIFY(player.preloaded.contains(QStringLiteral("navigate.wav")));
        QVERIFY(!player.preloaded.contains(QStringLiteral("startup.wav")));
        sfx.select();
        sfx.navigate();
        sfx.volume();
        sfx.toggled(false);
        QCOMPARE(player.played, (QStringList{"select.wav 0.5", "navigate.wav 0.3", "volume.wav 0.4", "toggle-off.wav 0.5"}));

        player.played.clear();
        write(QStringLiteral("ruya-a"), document({{"uiSoundGain", 1}}));
        QTRY_COMPARE(sfx.gain(), 1.0);
        sfx.navigate();
        write(QStringLiteral("ruya-a"), document({{"uiSoundGain", 0}}));
        QTRY_COMPARE(sfx.gain(), 0.0);
        sfx.select();                                    // silent
        write(QStringLiteral("ruya-a"), document({{"uiSoundGain", 3}}));
        QTRY_COMPARE(sfx.gain(), 1.0);                   // clamped
        sfx.back();
        write(QStringLiteral("ruya-a"), document({{"uiSoundGain", -1}}));
        QTRY_COMPARE(sfx.gain(), 0.0);
        sfx.back();                                      // silent
        write(QStringLiteral("ruya-a"), document({{"uiSoundGain", QJsonValue::Null}}));
        QTRY_COMPARE(sfx.gain(), 1.0);                   // missing
        sfx.error();
        QCOMPARE(player.played, (QStringList{"navigate.wav 0.6", "back.wav 1", "error.wav 1"}));
        QCOMPARE(player.preloaded.size(), int(Sfx::Cue::ToggleOff) + 1);   // a gain change loads nothing again
    }

    // Which file: the chosen theme's when it is a folder of the sounds directory, the bundled theme's for a cue
    // it does not name; a `user:` theme, a path and a file outside the folder play the bundled theme.
    void sfxFollowsTheSoundTheme()
    {
        const ScopedEnv dry("RUYA_SOUNDS_DRY", QByteArray());
        const QString sounds = m_root->filePath(QStringLiteral("sounds"));
        writeTheme(sounds + QStringLiteral("/dreamglass"), {{"select", "select.wav"}, {"back", "back.wav"}},
                   {"select.wav", "back.wav"});
        writeTheme(sounds + QStringLiteral("/chime"), {{"select", "ding.wav"}, {"back", "../dreamglass/back.wav"}},
                   {"ding.wav"});
        write(QStringLiteral("ruya-a"), document({{"soundTheme", "chime"}}));
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        RecordingPlayer player;
        AppSfx sfx(&reader, &player, sounds);
        QCOMPARE(sfx.file(Sfx::Cue::Select), QUrl::fromLocalFile(sounds + QStringLiteral("/chime/ding.wav")));
        QCOMPARE(sfx.file(Sfx::Cue::Back), QUrl::fromLocalFile(sounds + QStringLiteral("/dreamglass/back.wav")));
        QCOMPARE(sfx.file(Sfx::Cue::Navigate), QUrl());   // no theme names it: silent
        sfx.navigate();
        QCOMPARE(player.played, QStringList{});
        for (const char *theme : {"user:chime", "../sounds/chime", ""}) {
            write(QStringLiteral("ruya-a"), document({{"soundTheme", theme}}));
            QTRY_COMPARE(sfx.file(Sfx::Cue::Select), QUrl::fromLocalFile(sounds + QStringLiteral("/dreamglass/select.wav")));
            write(QStringLiteral("ruya-a"), document({{"soundTheme", "chime"}}));
            QTRY_COMPARE(sfx.file(Sfx::Cue::Select), QUrl::fromLocalFile(sounds + QStringLiteral("/chime/ding.wav")));
        }
    }

    // RUYA_SOUNDS_DRY: the player is never asked, neither to load nor to play.
    void sfxDryMutes()
    {
        const ScopedEnv dry("RUYA_SOUNDS_DRY", "1");
        write(QStringLiteral("ruya-a"), document());
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        RecordingPlayer player;
        AppSfx sfx(&reader, &player, QStringLiteral(RUYA_SOUND_SOURCE));
        QVERIFY(!sfx.file(Sfx::Cue::Select).isEmpty());
        sfx.select();
        sfx.navigate();
        QCOMPARE(player.preloaded, QStringList{});
        QCOMPARE(player.played, QStringList{});
    }

    // No sound server socket (no --socket=pulseaudio, or the profile's pulse server is down): no player, one
    // log line, and every cue is silent; with the socket there, the default player.
    void sfxWithoutASocketStaysSilent()
    {
        QTemporaryDir runtime;
        QVERIFY(runtime.isValid());
        const ScopedEnv server("PULSE_SERVER", QByteArray());
        const ScopedEnv xdg("XDG_RUNTIME_DIR", QFile::encodeName(runtime.path()));
        const QString socket = runtime.path() + QStringLiteral("/pulse/native");
        QCOMPARE(AppSfx::pulseSocket(), socket);
        QTest::ignoreMessage(QtInfoMsg, qPrintable(QStringLiteral("ruya-apphost: no sound server socket (%1); the UI sounds are off").arg(socket)));
        QObject owner;
        QCOMPARE(AppSfx::defaultPlayer(&owner), nullptr);
        {
            const ScopedEnv dry("RUYA_SOUNDS_DRY", QByteArray());
            AppSfx sfx(nullptr, nullptr, QStringLiteral(RUYA_SOUND_SOURCE));
            sfx.select();   // nothing to play through, no crash
        }
        // Session1's PULSE_SERVER wins over the runtime folder; a missing socket there is no player either.
        {
            const ScopedEnv session("PULSE_SERVER", QFile::encodeName(QStringLiteral("unix:") + runtime.path() + QStringLiteral("/gone")));
            QCOMPARE(AppSfx::pulseSocket(), runtime.path() + QStringLiteral("/gone"));
            QTest::ignoreMessage(QtInfoMsg, QRegularExpression(QStringLiteral("no sound server socket .*/gone[)]")));
            QCOMPARE(AppSfx::defaultPlayer(&owner), nullptr);
        }
        QVERIFY(QDir(runtime.path()).mkpath(QStringLiteral("pulse")));
        QFile stand(socket);   // stands in for the socket: the check only looks for the path
        QVERIFY(stand.open(QIODevice::WriteOnly));
        stand.close();
        QVERIFY(qobject_cast<MixedCuePlayer *>(AppSfx::defaultPlayer(&owner)));
    }

    // The default player reads each file once, off the GUI thread: a file it cannot read is complained about once,
    // however often it is asked for, and from the cue thread; the log line does not name another program.
    void playerReadsAFileOnceOffTheGuiThread()
    {
        complaints.clear();
        complaintThreads.clear();
        MixedCuePlayer player;
        QCOMPARE(player.worker(), nullptr);         // no output before there is something to play
        const QUrl missing = QUrl::fromLocalFile(m_root->filePath(QStringLiteral("missing.wav")));
        handlerBefore = qInstallMessageHandler(complaint);
        player.preload(missing);
        player.preload(missing);
        player.play(missing, 1.0);
        // The cue thread has done all of it when it answers.
        const bool answered = player.worker()
            && QMetaObject::invokeMethod(player.worker(), [] {}, Qt::BlockingQueuedConnection);
        qInstallMessageHandler(handlerBefore);
        QVERIFY(answered);
        const QStringList about = complaints.filter(QStringLiteral("missing.wav"));
        QCOMPARE(about.size(), 1);
        QVERIFY2(about.first().startsWith(QLatin1String("ruya-cues: UI sound ")), qPrintable(about.first()));
        QVERIFY(complaintThreads.at(complaints.indexOf(about.first())) != QThread::currentThread());
    }

    // The default player ends on aboutToQuit (ADR-015 A4.3 amendment, point 4): its worker is destroyed on the cue
    // thread while the application exists. An AppSfx that plays afterwards is silent. As a child of the application
    // alone it would end inside ~QCoreApplication.
    void playerEndsBeforeTheApplication()
    {
        const ScopedEnv dry("RUYA_SOUNDS_DRY", QByteArray());
        auto *player = new MixedCuePlayer(QCoreApplication::instance());
        AppSfx sfx(nullptr, player, QStringLiteral(RUYA_SOUND_SOURCE));
        QVERIFY(player->worker());
        QThread *const cueThread = player->worker()->thread();
        QVERIFY(cueThread != QThread::currentThread());
        std::atomic<QThread *> endedOn = nullptr;
        std::atomic<bool> hadApplication = false;
        connect(player->worker(), &QObject::destroyed, player->worker(), [&] {
            endedOn = QThread::currentThread();
            hadApplication = QCoreApplication::instance() != nullptr;
        }, Qt::DirectConnection);
        QTimer::singleShot(0, QCoreApplication::instance(), &QCoreApplication::quit);
        QCoreApplication::exec();                   // ends with aboutToQuit
        QCOMPARE(endedOn.load(), cueThread);
        QVERIFY(hadApplication);
        QCOMPARE(player->worker(), nullptr);
        sfx.select();                               // silent, no crash
        const QUrl unseen = QUrl::fromLocalFile(m_root->filePath(QStringLiteral("unseen.wav")));
        player->preload(unseen);                    // a file it does not have yet opens nothing again
        player->play(unseen, 1.0);
        QCOMPARE(player->worker(), nullptr);
        delete player;
        sfx.select();
    }

    // Every cue of the kit's Sfx has a file in the bundled theme the extension ships (shell/sounds/dreamglass,
    // apphost/CMakeLists.txt installs its cue files but startup).
    void everySfxCueHasAFile()
    {
        AppSfx sfx(nullptr, nullptr, QStringLiteral(RUYA_SOUND_SOURCE));
        const QMetaEnum cues = QMetaEnum::fromType<Sfx::Cue>();
        QCOMPARE(cues.keyCount(), int(Sfx::Cue::ToggleOff) + 1);
        for (int i = 0; i < cues.keyCount(); ++i) {
            const auto cue = Sfx::Cue(cues.value(i));
            const QUrl file = sfx.file(cue);
            QVERIFY2(!file.isEmpty(), qPrintable(QStringLiteral("%1 has no file in theme.json").arg(AppSfx::cueKey(cue))));
            QVERIFY2(QFileInfo(file.toLocalFile()).isFile(), qPrintable(file.toLocalFile()));
            QVERIFY(file.fileName() != QLatin1String("startup.wav"));
        }
    }

    // install() without a reader, called twice (RUY-1803): one KitUiReader for the process (one watch), the
    // second call does nothing. Off the console there is no folder, so the one reader warns once.
    void installTwiceMakesOneReader()
    {
        QTest::ignoreMessage(QtWarningMsg, QRegularExpression(QStringLiteral("ruya-apphost: (no ui.json folder|cannot watch)")));
        RuyaAppHost::install();
        RuyaAppHost::install();
        QCOMPARE(QCoreApplication::instance()->findChildren<KitUiReader *>(Qt::FindDirectChildrenOnly).size(), 1);
        RuyaKit::setThemeProvider({});
        RuyaKit::setInputProvider({});
        RuyaKit::setSoundProvider({});
    }

    // install(): an engine's ThemeSource is the app host's and follows the file live, and the Theme tokens
    // over it too (an unknown theme key shows the default theme: Themes.byKey, the one list of keys).
    void installInAnEngine()
    {
        write(QStringLiteral("ruya-a"), document());
        KitUiReader reader(m_root->path(), QStringLiteral("ruya-a"));
        QTemporaryDir runtime;   // no sound server socket in it
        const ScopedEnv server("PULSE_SERVER", QByteArray());
        const ScopedEnv xdg("XDG_RUNTIME_DIR", QFile::encodeName(runtime.path()));
        QTest::ignoreMessage(QtInfoMsg, QRegularExpression(QStringLiteral("^ruya-apphost: no sound server socket")));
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
            // The InputSource is the app host's too, over the same reader (RUY-1788).
            auto *input = qobject_cast<UiInputSource *>(engine.singletonInstance<InputSource *>("RuyaKit", "InputSource"));
            QVERIFY(input);
            QCOMPARE(input->activeFamily(), QStringLiteral("xbox"));
            // The Sfx sink is AppSfx over the same reader (RUY-1785): no socket here, so no player.
            auto *sfx = qobject_cast<AppSfx *>(engine.singletonInstance<Sfx *>("RuyaKit", "Sfx"));
            QVERIFY(sfx);
            QCOMPARE(sfx->gain(), 0.5);
            QCOMPARE(tokens->property("key").toString(), QStringLiteral("midnight"));
            QCOMPARE(tokens->property("scale").toReal(), 1.5);
            QCOMPARE(tokens->property("blur").toReal(), 32.0);   // balanced
            write(QStringLiteral("ruya-a"), document({{"theme", "no-such-theme"}, {"tier", "performance"}}));
            QTRY_COMPARE(tokens->property("theme").toString(), QStringLiteral("no-such-theme"));
            QTRY_COMPARE(tokens->property("key").toString(), QStringLiteral("dreamglass"));
            QCOMPARE(tokens->property("blur").toReal(), 0.0);
        }
        RuyaKit::setThemeProvider({});
        RuyaKit::setInputProvider({});
        RuyaKit::setSoundProvider({});
    }
};

QTEST_MAIN(TestAppHost)

#include "tst_ruyaapphost.moc"
