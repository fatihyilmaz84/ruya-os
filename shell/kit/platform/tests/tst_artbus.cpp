// The kit's box art over a real bus (RUY-1800): BoxArtLoader and DBusDoorBackend against a stand-in door that gives
// real fds (this program again, as its own process), on a dbus-daemon of this test's own whose limits are out of
// the way. What only this can see: libdbus, under QtDBus, cuts the connection at a reply with more than 16 fds.
// Linux only.

#include "BoxArtLoader.h"
#include "DBusDoorBackend.h"

#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusContext>
#include <QDBusMetaType>
#include <QDBusUnixFileDescriptor>
#include <QDir>
#include <QImage>
#include <QImageReader>
#include <QProcess>
#include <QTemporaryDir>
#include <QtTest>

#include <algorithm>

using namespace ruya::boxart;
using namespace ruya::platform1;

struct ArtRecord
{
    QString id;
    QString token;
    QDBusUnixFileDescriptor file;
};
Q_DECLARE_METATYPE(ArtRecord)

QDBusArgument &operator<<(QDBusArgument &arg, const ArtRecord &r)
{
    arg.beginStructure();
    arg << r.id << r.token << r.file;
    arg.endStructure();
    return arg;
}
const QDBusArgument &operator>>(const QDBusArgument &arg, ArtRecord &r)
{
    arg.beginStructure();
    arg >> r.id >> r.token >> r.file;
    arg.endStructure();
    return arg;
}

namespace {

// A lossless WebP of 4 x 6 pixels.
const QByteArray Webp = QByteArray::fromBase64("UklGRi4AAABXRUJQVlA4TCIAAAAvA0ABAJkKRPQ/NhEF738YCLJtQKdwf4YjNAP4GupIxbwA");

// How many fds of this process are the file `path`.
qsizetype openFdsOf(const QString &path)
{
    const QDir fds(QStringLiteral("/proc/self/fd"));
    const QStringList names = fds.entryList(QDir::AllEntries | QDir::System | QDir::NoDotAndDotDot);
    return std::count_if(names.cbegin(), names.cend(), [&](const QString &fd) { return QFile::symLinkTarget(fds.filePath(fd)) == path; });
}

} // namespace

// The door: OpenArt gives every id's cover.
class Door : public QObject, protected QDBusContext
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.ruyaos.Platform1.RomsManage")

public:
    explicit Door(const QString &cover)
        : m_cover(cover)
    {
    }

public slots:
    QString OpenArt(const QStringList &ids, QList<ArtRecord> &art)
    {
        for (const QString &id : ids) {
            QFile file(m_cover);
            if (file.open(QIODevice::ReadOnly))
                art.append({id, QStringLiteral("t1"), QDBusUnixFileDescriptor(file.handle())});
        }
        return QStringLiteral("ok");
    }
    QString DeleteArtwork() { return QStringLiteral("ok"); }

private:
    const QString m_cover;
};

class ArtBus : public QObject
{
    Q_OBJECT

private:
    QTemporaryDir m_dir;
    QProcess m_daemon;
    QProcess m_door;
    QString m_cover;

private slots:
    void initTestCase()
    {
        QVERIFY(m_dir.isValid());
        QFile config(m_dir.filePath(QStringLiteral("bus.conf")));
        QVERIFY(config.open(QIODevice::WriteOnly));
        config.write("<!DOCTYPE busconfig PUBLIC \"-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN\" "
                     "\"http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd\">\n"
                     "<busconfig><type>session</type><listen>unix:dir=" + m_dir.path().toUtf8() + "</listen>"
                     "<policy context=\"default\"><allow send_destination=\"*\" eavesdrop=\"true\"/>"
                     "<allow eavesdrop=\"true\"/><allow own=\"*\"/></policy>"
                     "<limit name=\"max_message_unix_fds\">256</limit></busconfig>\n");
        config.close();
        QFile cover(m_dir.filePath(QStringLiteral("door-cover")));
        QVERIFY(cover.open(QIODevice::WriteOnly));
        cover.write(Webp);
        m_cover = cover.fileName();
        cover.close();

        m_daemon.start(QStringLiteral("dbus-daemon"),
                       {QStringLiteral("--config-file=") + config.fileName(), QStringLiteral("--nofork"), QStringLiteral("--print-address")});
        QVERIFY2(m_daemon.waitForStarted(), "dbus-daemon is needed (package dbus-daemon)");
        QVERIFY(m_daemon.waitForReadyRead());
        const QByteArray address = m_daemon.readLine().trimmed();
        QVERIFY(!address.isEmpty());
        qputenv("DBUS_SYSTEM_BUS_ADDRESS", address);   // before the binding first asks for the system bus

        m_door.start(QCoreApplication::applicationFilePath(), {QStringLiteral("--door"), cover.fileName()});
        QVERIFY(m_door.waitForReadyRead());
        QCOMPARE(m_door.readLine().trimmed(), "ready");
    }

    void cleanupTestCase()
    {
        m_door.terminate();
        QVERIFY(m_door.waitForFinished());
        m_daemon.terminate();
        QVERIFY(m_daemon.waitForFinished());
    }

    // A page of 40 cards: every cover comes, every fd closes, and the app is still on the bus.
    void a_page_of_forty_covers()
    {
        DoorCalls door(std::make_unique<DBusDoorBackend>(RomsManageInterface), RomsManageInterface);
        QList<qsizetype> calls;
        Loader loader(std::make_shared<Cache>(), [&](const QStringList &ids) {
            calls.append(ids.size());
            door.send("OpenArt", {ids});
        });
        QStringList deleted;
        qsizetype most = 0;
        connect(door.backend(), &DoorBackend::replied, &loader,
                [&](int, const QString &member, const QString &status, const QVariantList &values) {
                    if (member == QLatin1String("OpenArt")) {
                        most = std::max(most, openFdsOf(m_cover));
                        loader.answered(status, values.value(0).toList());
                    } else {
                        deleted.append(status);
                    }
                });
        std::atomic_int answers = 0;
        std::atomic_int pictures = 0;
        QList<RequestPtr> cards;
        for (int n = 1; n <= 40; ++n) {
            cards.append(std::make_shared<Request>(QStringLiteral("%1").arg(n, 32, 16, QLatin1Char('0')), QStringLiteral("t1"), QSize(),
                                                   [&](const QImage &image) {
                                                       pictures += image.isNull() ? 0 : 1;
                                                       ++answers;
                                                   }));
            loader.want(cards.last());
        }
        QTRY_COMPARE_WITH_TIMEOUT(answers.load(), 40, 20000);
        QCOMPARE(calls, QList<qsizetype>({16, 16, 8}));
        for (const RequestPtr &card : cards)
            QCOMPARE(loader.cache()->find(card->id, card->token).bytes, Webp);
        QCOMPARE(pictures.load(), 40);
        QVERIFY2(most >= MaxIds, "the covers came as fds");
        QTRY_COMPARE(openFdsOf(m_cover), 0);
        door.send("DeleteArtwork", {});
        QTRY_COMPARE(deleted, QStringList({"ok"}));
    }
};

static int serve(const QString &cover)
{
    qDBusRegisterMetaType<ArtRecord>();
    qDBusRegisterMetaType<QList<ArtRecord>>();
    Door door(cover);
    QDBusConnection bus = QDBusConnection::systemBus();
    if (!bus.registerObject(QString::fromLatin1(ObjectPath), &door, QDBusConnection::ExportAllSlots)
        || !bus.registerService(QString::fromLatin1(Service)))
        qFatal("the door: %s", qPrintable(bus.lastError().message()));
    puts("ready");
    fflush(stdout);
    return QCoreApplication::exec();
}

int main(int argc, char *argv[])
{
    QCoreApplication app(argc, argv);
    if (argc == 3 && qstrcmp(argv[1], "--door") == 0)
        return serve(QFile::decodeName(argv[2]));
    if (!QImageReader::supportedImageFormats().contains("webp"))
        qFatal("Qt's WebP plugin is needed (package qt6-qtimageformats)");
    ArtBus test;
    return QTest::qExec(&test, argc, argv);
}

#include "tst_artbus.moc"
