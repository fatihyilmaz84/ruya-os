// The kit's box art (RUY-1800, ADR-048 A33) against a door the test plays: what BoxArtLoader asks and when, what it
// does with each answer, and that every file is closed on every path. The pictures are PNG here (DoorFile::format).

#include "BoxArtLoader.h"
#include "DoorFile.h"

#include <QBuffer>
#include <QImage>
#include <QSemaphore>
#include <QThread>
#include <QThreadPool>
#include <QVariantMap>
#include <QtTest>

using namespace ruya::boxart;

namespace {

std::atomic_int openFiles = 0;
std::atomic_int reads = 0;
std::atomic_bool readOnGuiThread = false;

QByteArray png(const QSize &size)
{
    QImage image(size, QImage::Format_RGB32);
    image.fill(Qt::red);
    QByteArray bytes;
    QBuffer buffer(&bytes);
    buffer.open(QIODevice::WriteOnly);
    image.save(&buffer, "PNG");
    return bytes;
}

class TestFile : public DoorFile
{
public:
    explicit TestFile(const QByteArray &bytes)
        : m_bytes(bytes)
    {
        ++openFiles;
    }
    ~TestFile() override { --openFiles; }
    QByteArray read(qint64 most) override
    {
        ++reads;
        if (QThread::currentThread() == qApp->thread())
            readOnGuiThread = true;
        // As QFile::read: room for all it may read.
        QByteArray bytes;
        bytes.reserve(most);
        return bytes.append(m_bytes.left(most));
    }
    QByteArray format() const override { return "png"; }

private:
    const QByteArray m_bytes;
};

// Read once `gate` lets it.
class HeldFile final : public TestFile
{
public:
    HeldFile(const QByteArray &bytes, QSemaphore *gate)
        : TestFile(bytes)
        , m_gate(gate)
    {
    }
    QByteArray read(qint64 most) override
    {
        m_gate->acquire();
        return TestFile::read(most);
    }

private:
    QSemaphore *const m_gate;
};

QString idOf(int n)
{
    return QStringLiteral("%1").arg(n, 32, 16, QLatin1Char('0'));
}

QStringList idsOf(int from, int count)
{
    QStringList ids;
    for (int n = from; n < from + count; ++n)
        ids.append(idOf(n));
    return ids;
}

QVariantMap record(const QString &id, const QString &token, const QByteArray &bytes)
{
    return {{QStringLiteral("id"), id}, {QStringLiteral("token"), token},
            {QStringLiteral("file"), QVariant::fromValue(DoorFilePtr(std::make_shared<TestFile>(bytes)))}};
}

QVariantList records(const QStringList &ids, const QString &token = QStringLiteral("t1"))
{
    static const QByteArray bytes = png(QSize(20, 30));
    QVariantList out;
    for (const QString &id : ids)
        out.append(record(id, token, bytes));
    return out;
}

// A card: its request and the one answer it got.
struct Card
{
    RequestPtr request;
    std::atomic_int answers = 0;
    std::atomic_bool picture = false;
    QImage image;   // read it only once answers is 1
};

// Refills once an hour: what the burst allows is all there is.
Pace noRefill()
{
    Pace p;
    p.refillMs = 3600 * 1000;
    return p;
}

// The burst never runs low.
Pace quick()
{
    Pace p;
    p.burst = 1000;
    p.busyMs = 1;
    return p;
}

} // namespace

class BoxArt : public QObject
{
    Q_OBJECT

private:
    // The loader and what it sent.
    struct Door
    {
        explicit Door(const Pace &pace = quick(), qsizetype cacheBytes = MaxCacheBytes)
            : loader(new Loader(std::make_shared<Cache>(cacheBytes), [this](const QStringList &ids) { calls.append(ids); }, pace))
        {
        }

        Card *want(int n, const QString &token = QStringLiteral("t1"), const QSize &size = {})
        {
            Card *card = cards.emplace_back(std::make_unique<Card>()).get();
            card->request = std::make_shared<Request>(idOf(n), token, size, [card](const QImage &image) {
                card->image = image;
                card->picture = !image.isNull();
                ++card->answers;
            });
            loader->want(card->request);
            return card;
        }
        QList<Card *> wantAll(int from, int count)
        {
            QList<Card *> out;
            for (int n = from; n < from + count; ++n)
                out.append(want(n));
            return out;
        }

        std::vector<std::unique_ptr<Card>> cards;
        QList<QStringList> calls;
        std::unique_ptr<Loader> loader;
    };

    // A worker answers the card first and then queues its word to the loader (readingDone): wait for both.
    static void workersWordsArrive()
    {
        QThreadPool::globalInstance()->waitForDone();
        QCoreApplication::processEvents();
    }

    static bool all(const QList<Card *> &cards, bool picture)
    {
        return std::all_of(cards.cbegin(), cards.cend(), [picture](const Card *c) { return c->answers == 1 && c->picture == picture; });
    }

private slots:
    void init()
    {
        QCOMPARE(openFiles.load(), 0);
        reads = 0;
        readOnGuiThread = false;
    }

    void cleanup() { QTRY_COMPARE(openFiles.load(), 0); }

    void a_screen_of_cards_is_one_call()
    {
        Door door;
        const QList<Card *> cards = door.wantAll(1, 12);
        QCOMPARE(door.calls.size(), 0);
        QTRY_COMPARE(door.calls.size(), 1);
        QCOMPARE(door.calls.first(), idsOf(1, 12));
        door.loader->answered("ok", records(door.calls.first()));
        QTRY_VERIFY(all(cards, true));
        QVERIFY(!readOnGuiThread);
        QCOMPARE(door.calls.size(), 1);
    }

    // A slow machine brings a screen's cards one by one (RUY-2183): the call waits for the last of them.
    void a_call_waits_until_no_more_cards_come()
    {
        Pace pace = quick();
        pace.collectMs = 100;
        pace.collectMostMs = 60 * 1000;
        Door door(pace);
        door.want(1);
        QTest::qSleep(pace.collectMs / 2);
        door.want(2);
        QElapsedTimer clock;
        clock.start();
        QTRY_COMPARE(door.calls.size(), 1);
        QVERIFY2(clock.elapsed() >= pace.collectMs - 1, qPrintable(QString::number(clock.elapsed())));
        QCOMPARE(door.calls.first(), idsOf(1, 2));
    }
    // Its request stands behind the timer in the event queue, for the GUI thread was at work.
    void a_card_that_asked_while_the_gui_thread_worked_is_in_the_call()
    {
        Door door;
        door.want(1);
        QMetaObject::invokeMethod(this, [&door] { door.want(2); }, Qt::QueuedConnection);
        QTest::qSleep(2 * Pace().collectMs);
        QTRY_COMPARE(door.calls.size(), 1);
        QCOMPARE(door.calls.first(), idsOf(1, 2));
    }
    void a_call_does_not_wait_longer_than_its_bound()
    {
        Pace pace = quick();
        pace.collectMs = 60 * 1000;
        pace.collectMostMs = 20;
        Door door(pace);
        door.want(1);
        QTRY_COMPARE(door.calls.size(), 1);
    }
    void a_full_call_does_not_wait()
    {
        Pace pace = quick();
        pace.collectMs = pace.collectMostMs = 60 * 1000;
        Door door(pace);
        door.wantAll(1, 15);
        door.want(15);   // the same entry on another card
        QTest::qWait(3 * Pace().collectMs);
        QCOMPARE(door.calls.size(), 0);
        door.want(16);
        QTRY_COMPARE(door.calls.size(), 1);
        QCOMPARE(door.calls.first(), idsOf(1, 16));
    }
    // The next call leaves out what a worker still reads, so it does not make the call full.
    void a_cover_that_is_being_read_does_not_fill_a_call()
    {
        Pace pace = quick();
        pace.collectMs = pace.collectMostMs = 60 * 1000;
        Door door(pace);
        door.wantAll(1, 16);
        QTRY_COMPARE(door.calls.size(), 1);
        QSemaphore gate;
        QVariantList held;
        for (int n = 1; n <= 16; ++n) {
            held.append(QVariantMap{{QStringLiteral("id"), idOf(n)}, {QStringLiteral("token"), QStringLiteral("t1")},
                                    {QStringLiteral("file"), QVariant::fromValue(DoorFilePtr(std::make_shared<HeldFile>(png(QSize(20, 30)), &gate)))}});
        }
        door.loader->answered("ok", held);
        for (int n = 1; n <= 15; ++n)
            door.want(n, "t2");
        door.want(17);
        QTest::qWait(3 * Pace().collectMs);
        const qsizetype early = door.calls.size();
        gate.release(16);
        QCOMPARE(early, 1);
        QTRY_COMPARE(door.calls.size(), 2);
        QCOMPARE(door.calls.last().size(), 16);
        QThreadPool::globalInstance()->waitForDone();
    }
    // What came during a call is collected as well, not sent with the answer.
    void the_next_call_collects_too()
    {
        Door door;
        door.wantAll(1, 16);
        QTRY_COMPARE(door.calls.size(), 1);
        door.want(17);
        door.loader->answered("ok", records(door.calls.first()));
        door.want(18);
        QCOMPARE(door.calls.size(), 1);
        QTRY_COMPARE(door.calls.size(), 2);
        QCOMPARE(door.calls.last(), idsOf(17, 2));
    }

    void at_most_16_ids_and_one_call_open()
    {
        Door door;
        const QList<Card *> cards = door.wantAll(1, 24);
        QTRY_COMPARE(door.calls.size(), 1);
        QCOMPARE(door.calls.first(), idsOf(1, 16));
        door.want(1);   // the same entry on another card: no second place in a call
        QTest::qWait(3 * Pace().collectMs);
        QCOMPARE(door.calls.size(), 1);
        door.loader->answered("ok", records(door.calls.first()));
        QTRY_COMPARE(door.calls.size(), 2);
        QCOMPARE(door.calls.last(), idsOf(17, 8));
        door.loader->answered("ok", records(door.calls.last()));
        QTRY_VERIFY(all(cards, true));
        QTRY_COMPARE(door.cards.back()->answers.load(), 1);
        QVERIFY(door.cards.back()->picture);
        QCOMPARE(door.calls.size(), 2);
    }

    // On a scroll the cards that came last are the ones on screen.
    void what_was_asked_for_last_comes_first()
    {
        Door door;
        door.wantAll(1, 20);
        QTRY_COMPARE(door.calls.size(), 1);
        door.loader->answered("busy", {});
        door.wantAll(100, 14);
        QTRY_COMPARE(door.calls.size(), 2);
        QCOMPARE(door.calls.last(), idsOf(100, 14) + idsOf(1, 2));
    }

    void a_card_that_is_gone_is_dropped()
    {
        Door door;
        QList<Card *> cards = door.wantAll(1, 3);
        cards[0]->request->cancel();
        QCOMPARE(cards[0]->answers.load(), 1);
        QTRY_COMPARE(door.calls.size(), 1);
        QCOMPARE(door.calls.first(), idsOf(2, 2));
        cards[1]->request->cancel();
        door.loader->answered("ok", records(door.calls.first()));
        QTRY_VERIFY(cards[2]->picture);
        QCOMPARE(reads.load(), 1);   // the gone card's file was closed unread
        QVERIFY(all({cards[0], cards[1]}, false));
        QVERIFY(door.loader->cache()->find(idOf(2), "t1").bytes.isEmpty());
    }

    // The door gives the app 10 calls, then 2 a second. Art leaves five of them to Play, Delete and the rest.
    void art_leaves_the_app_half_its_calls()
    {
        Door door(noRefill());
        for (int call = 1; call <= 5; ++call) {
            door.want(call);
            QTRY_COMPARE(door.calls.size(), call);
            door.loader->answered("ok", records({idOf(call)}));
        }
        door.want(6);
        QTest::qWait(5 * Pace().collectMs);
        QCOMPARE(door.calls.size(), 5);

        Door busyApp(noRefill());
        for (int i = 0; i < 4; ++i)
            busyApp.loader->spent();
        busyApp.want(1);
        QTRY_COMPARE(busyApp.calls.size(), 1);
        busyApp.loader->answered("ok", records({idOf(1)}));
        busyApp.want(2);
        QTest::qWait(5 * Pace().collectMs);
        QCOMPARE(busyApp.calls.size(), 1);
    }

    void art_goes_on_when_calls_are_back()
    {
        Pace pace;
        pace.refillMs = 20;
        Door door(pace);
        for (int i = 0; i < 10; ++i)
            door.loader->spent();
        const QList<Card *> cards = door.wantAll(1, 2);
        QElapsedTimer clock;
        clock.start();
        QTRY_COMPARE(door.calls.size(), 1);
        QVERIFY2(clock.elapsed() >= 5 * pace.refillMs, "six calls had to come back first");
        door.loader->answered("ok", records(door.calls.first()));
        QTRY_VERIFY(all(cards, true));
    }

    void busy_and_rate_limited_are_asked_again_with_a_bound_data()
    {
        QTest::addColumn<QString>("status");
        QTest::newRow("busy") << "busy";
        QTest::newRow("rate-limited") << "rate-limited";
    }
    void busy_and_rate_limited_are_asked_again_with_a_bound()
    {
        QFETCH(QString, status);
        Pace pace = quick();
        pace.refillMs = 1;
        Door door(pace);
        Card *card = door.want(1);
        for (int call = 1; call < pace.tries; ++call) {
            QTRY_COMPARE(door.calls.size(), call);
            door.loader->answered(status, {});
            QCOMPARE(card->answers.load(), 0);
        }
        QTRY_COMPARE(door.calls.size(), pace.tries);
        door.loader->answered(status, {});
        QCOMPARE(card->answers.load(), 1);
        QVERIFY(!card->picture);
        QTest::qWait(5 * pace.collectMs);
        QCOMPARE(door.calls.size(), pace.tries);
        // That was not "no art": the next card asks.
        Card *next = door.want(1);
        QTRY_COMPARE(door.calls.size(), pace.tries + 1);
        door.loader->answered("ok", records({idOf(1)}));
        QTRY_VERIFY(next->picture);
    }

    // A card that joins while another's call is open has all its tries: that call was not its own.
    void the_tries_are_counted_for_each_card()
    {
        const Pace pace = quick();
        Door door(pace);
        Card *first = door.want(1);
        QTRY_COMPARE(door.calls.size(), 1);
        Card *late = door.want(2);
        for (int call = 1; call < pace.tries; ++call) {
            QTRY_COMPARE(door.calls.size(), call);
            door.loader->answered("busy", {});
        }
        QTRY_COMPARE(door.calls.size(), pace.tries);
        QCOMPARE(door.calls.last(), QStringList({idOf(2), idOf(1)}));
        door.loader->answered("busy", {});
        QCOMPARE(first->answers.load(), 1);
        QCOMPARE(late->answers.load(), 0);
        QTRY_COMPARE(door.calls.size(), pace.tries + 1);
        QCOMPARE(door.calls.last(), QStringList({idOf(2)}));
        door.loader->answered("ok", records({idOf(2)}));
        QTRY_VERIFY(late->picture);
    }

    void another_refusal_ends_the_wait_and_is_not_remembered()
    {
        Door door;
        Card *card = door.want(1);
        QTRY_COMPARE(door.calls.size(), 1);
        QTest::ignoreMessage(QtWarningMsg, "ruya-platform-binding: OpenArt: failed");
        door.loader->answered("failed", {});
        QVERIFY(all({card}, false));
        door.want(1);
        QTRY_COMPARE(door.calls.size(), 2);
    }

    // A33.3: asked for again once its token changes, EntriesChanged names it or its page is opened anew.
    void an_id_left_out_is_not_asked_for_again()
    {
        Door door;
        const QList<Card *> cards = door.wantAll(1, 2);
        QTRY_COMPARE(door.calls.size(), 1);
        Card *during = door.want(1);
        door.loader->answered("ok", records({idOf(2)}));
        QVERIFY(all({cards[0], during}, false));
        QTRY_VERIFY(cards[1]->picture);
        QVERIFY(all({door.want(1)}, false));
        QTest::qWait(3 * Pace().collectMs);
        QCOMPARE(door.calls.size(), 1);

        door.want(1, "t2");
        QTRY_COMPARE(door.calls.size(), 2);
        door.loader->answered("ok", {});
        door.loader->listed({idOf(9)});
        QVERIFY(all({door.want(1)}, false));
        door.loader->listed({idOf(1)});
        door.want(1);
        QTRY_COMPARE(door.calls.size(), 3);
        door.loader->answered("ok", {});
        door.loader->entriesChanged({idOf(1)});
        door.want(1);
        QTRY_COMPARE(door.calls.size(), 4);
        door.loader->answered("ok", {});
        door.loader->listed({});
        door.want(1);
        QTRY_COMPARE(door.calls.size(), 5);
    }

    // The line the VM check waits for is said for a picture that decoded, not for one whose header alone is good (its data ends early).
    void the_first_cover_is_said_once_it_decoded()
    {
        Door door;
        const QByteArray whole = png(QSize(40, 60));
        const Card *cut = door.want(1);
        QTRY_COMPARE(door.calls.size(), 1);
        QTest::ignoreMessage(QtWarningMsg, QRegularExpression("the box art of .*1: it does not decode"));
        door.loader->answered("ok", {record(idOf(1), "t1", whole.chopped(30))});
        QTRY_COMPARE(cut->answers.load(), 1);
        QVERIFY(!cut->picture);
        const Card *card = door.want(2);
        QTRY_COMPARE(door.calls.size(), 2);
        QTest::ignoreMessage(QtInfoMsg, "ruya-platform-binding: box art: the first cover is decoded (png, 20 x 30)");
        door.loader->answered("ok", records({idOf(2)}));
        QTRY_VERIFY(card->picture);
        QTRY_COMPARE(openFiles.load(), 0);
        workersWordsArrive();
    }

    // The part of its URL that makes a card ask again (RomsManage.artUrl): only for a cover that ended without a picture,
    // and only once something was read anew.
    void a_cover_that_was_not_there_gets_another_turn()
    {
        Door door;
        const auto turns = [&door](const QString &token = QStringLiteral("t1")) {
            return QList<int>{door.loader->turn(idOf(1), token), door.loader->turn(idOf(2), token), door.loader->turn(idOf(3), token)};
        };
        const QList<Card *> cards = door.wantAll(1, 3);   // 1 is there, 2 left out, 3 no picture
        QTRY_COMPARE(door.calls.size(), 1);
        QTest::ignoreMessage(QtInfoMsg, "ruya-platform-binding: box art: the first cover is decoded (png, 20 x 30)");
        QTest::ignoreMessage(QtWarningMsg, QRegularExpression("the box art of .*3: it is no png picture"));
        door.loader->answered("ok", records({idOf(1)}) << record(idOf(3), "t1", "text"));
        QTRY_VERIFY(cards[0]->answers && cards[1]->answers && cards[2]->answers);
        QTRY_COMPARE(openFiles.load(), 0);
        workersWordsArrive();
        QCOMPARE(turns(), QList<int>({0, 0, 0}));

        door.loader->listed({idOf(1), idOf(2)});
        QCOMPARE(turns(), QList<int>({0, 1, 0}));
        door.loader->listed({});
        QCOMPARE(turns(), QList<int>({0, 1, 1}));
        door.loader->listed({});
        QCOMPARE(turns(), QList<int>({0, 1, 1}));
        QCOMPARE(turns("t2"), QList<int>({0, 0, 0}));

        door.want(2);
        QTRY_COMPARE(door.calls.size(), 2);
        door.loader->answered("ok", {});
        door.loader->entriesChanged({idOf(2)});
        QCOMPARE(turns(), QList<int>({0, 2, 1}));

        // A call refused for good counts too; a cover that came after all keeps its URL.
        Card *refused = door.want(2);
        QTRY_COMPARE(door.calls.size(), 3);
        QTest::ignoreMessage(QtWarningMsg, "ruya-platform-binding: OpenArt: failed");
        door.loader->answered("failed", {});
        QVERIFY(all({refused}, false));
        Card *there = door.want(2);
        QTRY_COMPARE(door.calls.size(), 4);
        door.loader->answered("ok", records({idOf(2)}));
        QTRY_VERIFY(there->picture);
        QTRY_COMPARE(openFiles.load(), 0);
        workersWordsArrive();
        door.loader->listed({});
        QCOMPARE(turns(), QList<int>({0, 2, 1}));
    }

    void what_is_no_cover_is_refused_once_data()
    {
        QTest::addColumn<QByteArray>("bytes");
        QTest::addColumn<QString>("problem");
        QTest::newRow("nothing") << QByteArray() << "it cannot be read";
        QTest::newRow("no picture") << QByteArray("text") << "it is no png picture";
        QTest::newRow("too large") << png(QSize(MaxSide + 1, 2)) << "it is 1025 x 2 pixels, over 1024";
        QTest::newRow("too many bytes") << png(QSize(20, 30)) + QByteArray(MaxFileBytes, 'x') << "it is over 8388608 bytes";
    }
    void what_is_no_cover_is_refused_once()
    {
        QFETCH(QByteArray, bytes);
        QFETCH(QString, problem);
        Door door;
        Card *card = door.want(1);
        QTRY_COMPARE(door.calls.size(), 1);
        QTest::ignoreMessage(QtWarningMsg, qPrintable("ruya-platform-binding: the box art of " + idOf(1) + ": " + problem));
        door.loader->answered("ok", {record(idOf(1), "t1", bytes)});
        QTRY_VERIFY(all({card}, false));
        QTRY_VERIFY(all({door.want(1)}, false));
        QTest::qWait(3 * Pace().collectMs);
        QCOMPARE(door.calls.size(), 1);
        QCOMPARE(door.loader->cache()->bytes(), 0);
    }

    void the_largest_cover_is_taken()
    {
        QCOMPARE(problemOf({png(QSize(MaxSide, MaxSide)), "png"}), QString());
        // The format is the contract's, never the bytes' own.
        QVERIFY(!problemOf({png(QSize(20, 30)), "bmp"}).isEmpty());
    }

    // The door checks its answer (A33.7); a wrong record is still never drawn, and its file closes.
    void a_record_nobody_asked_for_is_closed()
    {
        Door door;
        Card *card = door.want(1);
        QTRY_COMPARE(door.calls.size(), 1);
        const QByteArray bytes = png(QSize(20, 30));
        door.loader->answered("ok", {record(idOf(7), "t1", bytes), record(idOf(1), "../x", bytes), record(idOf(1), "t1", bytes),
                                     record(idOf(1), "t2", bytes)});
        QTRY_VERIFY(card->picture);
        QTRY_COMPARE(openFiles.load(), 0);
        QCOMPARE(reads.load(), 1);
        QVERIFY(door.loader->cache()->find(idOf(7), "t1").bytes.isEmpty());
    }

    void a_cover_is_kept_under_the_token_it_came_with()
    {
        Door door;
        Card *card = door.want(1, "old");
        QTRY_COMPARE(door.calls.size(), 1);
        door.loader->answered("ok", records({idOf(1)}, "new"));
        QTRY_VERIFY(card->picture);
        QVERIFY(door.loader->cache()->find(idOf(1), "old").bytes.isEmpty());
        Card *next = door.want(1, "new");
        QTRY_VERIFY(next->picture);
        QCOMPARE(door.calls.size(), 1);
    }

    void the_cache_is_bounded_and_forgets_the_least_used()
    {
        const Picture picture{QByteArray(100, 'x'), "png"};
        Cache cache(250);
        cache.put(idOf(1), "t", picture, cache.epoch());
        cache.put(idOf(2), "t", picture, cache.epoch());
        QVERIFY(!cache.find(idOf(1), "t").bytes.isEmpty());
        cache.put(idOf(3), "t", picture, cache.epoch());
        QCOMPARE(cache.bytes(), 200);
        QVERIFY(cache.find(idOf(2), "t").bytes.isEmpty());
        QVERIFY(!cache.find(idOf(1), "t").bytes.isEmpty());
    }

    // "Delete artwork" while covers are on their way: none is kept.
    void a_dropped_cover_does_not_come_back()
    {
        Door door;
        Card *first = door.want(1);
        QTRY_COMPARE(door.calls.size(), 1);
        door.loader->answered("ok", records({idOf(1)}));
        QTRY_VERIFY(first->picture);
        const QByteArray kept = door.loader->cache()->find(idOf(1), "t1").bytes;
        QCOMPARE(door.loader->cache()->bytes(), kept.size());
        QVERIFY2(kept.capacity() < 2 * kept.size(), "the cache counts what it holds");
        door.loader->entriesChanged({idOf(5)});
        QVERIFY(door.loader->cache()->bytes() > 0);
        const QList<Card *> cards = door.wantAll(2, 3);
        QTRY_COMPARE(door.calls.size(), 2);
        door.loader->entriesChanged({idOf(1), idOf(2)});
        QCOMPARE(door.loader->cache()->bytes(), 0);
        door.loader->answered("ok", records(door.calls.last()));
        QTRY_VERIFY(all(cards, true));
        QVERIFY(door.loader->cache()->find(idOf(2), "t1").bytes.isEmpty());
        QVERIFY(!door.loader->cache()->find(idOf(3), "t1").bytes.isEmpty());
        door.want(5);
        QTRY_COMPARE(door.calls.size(), 3);
        door.loader->entriesChanged({});
        QCOMPARE(door.loader->cache()->bytes(), 0);
        door.loader->answered("ok", records({idOf(5)}));
        QTRY_COMPARE(door.cards.back()->answers.load(), 1);
        QCOMPARE(door.loader->cache()->bytes(), 0);
    }

    void the_end_of_the_loader_answers_every_card()
    {
        Door door;
        const QList<Card *> cards = door.wantAll(1, 40);
        QTRY_COMPARE(door.calls.size(), 1);
        door.loader->answered("ok", records(door.calls.first()));
        door.loader.reset();
        QTRY_VERIFY(std::all_of(cards.cbegin(), cards.cend(), [](const Card *c) { return c->answers == 1; }));
    }

    // Scaled down to cover the size asked for, never up; a side of 0 follows.
    void a_cover_is_decoded_at_the_size_it_is_drawn()
    {
        const Picture picture{png(QSize(200, 300)), "png"};
        QCOMPARE(decode(picture, QSize()).size(), QSize(200, 300));
        QCOMPARE(decode(picture, QSize(100, 100)).size(), QSize(100, 150));
        QCOMPARE(decode(picture, QSize(0, 30)).size(), QSize(20, 30));
        QCOMPARE(decode(picture, QSize(400, 0)).size(), QSize(200, 300));
        QVERIFY(decode({"text", "png"}, QSize()).isNull());
    }
};

QTEST_GUILESS_MAIN(BoxArt)

#include "tst_boxart.moc"
