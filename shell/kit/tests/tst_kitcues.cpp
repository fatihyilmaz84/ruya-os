// RuyaKitCues (ADR-015 A4.3 amendment, RUY-2200): the kit's private player of the UI cues, tested without QML and
// without hearing anything. CueFile reads a WAV, CueMixer sums the cues that sound, CueWorker feeds an output
// (played by FakeCueStream.h) and CueOutput owns the thread. Moved from the shell's tst_sounds.qml and
// tst_main.cpp (RUY-2198) assertion for assertion when the classes left the shell; the QML type SoundCue and its
// test stay there.
#include "CueFile.h"
#include "CueMixer.h"
#include "CueOutput.h"
#include "CueWorker.h"
#include "FakeCueStream.h"
#include "FakeSoundServer.h"
#include "SoundConnection.h"

#include <QFile>
#include <QMutex>
#include <QPointer>
#include <QProcess>
#include <QRegularExpression>
#include <QStringList>
#include <QTemporaryDir>
#include <QTest>

namespace {

QList<float> read(CueMixer &mixer, int frames)
{
    const QByteArray data = mixer.read(frames * CueMixer::FrameBytes);
    QList<float> out(data.size() / qsizetype(sizeof(float)));
    std::memcpy(out.data(), data.constData(), std::size_t(out.size()) * sizeof(float));
    return out;
}

CueMixer::Samples samples(QList<float> list)
{
    return std::make_shared<const QList<float>>(std::move(list));
}

bool same(const QList<float> &got, const QList<float> &want)
{
    bool same = got.size() == want.size();
    for (qsizetype i = 0; same && i < got.size(); ++i)
        same = qAbs(got[i] - want[i]) < 0.0001f;
    if (!same)
        qWarning() << "got" << got << "want" << want;
    return same;
}

// The queue's tests (RUY-2201): a decoder whose sample n says where it is, and a server that asks at a given time.
using namespace std::chrono_literals;
using Clock = SoundQueue::Time;

float sampleAt(qint64 n) { return float(n + 1) / 1048576.0f; }

void push(SoundQueue &queue, qint64 from, qint64 frames, std::chrono::milliseconds start, Clock now)
{
    QList<float> list;
    for (qint64 n = from; n < from + frames; ++n)
        list << sampleAt(n) << sampleAt(n);
    queue.push(list.constData(), frames, start, now);
}

QList<float> read(SoundQueue &queue, qint64 frames, Clock now)
{
    QList<float> out(frames * SoundQueue::Channels, -1.0f);
    queue.read(out.data(), frames, now);
    return out;
}

// The first frame of the block that is not silent, -1 for none.
int firstHeard(SoundQueue &queue, qint64 frames, Clock now)
{
    const QList<float> out = read(queue, frames, now);
    for (qsizetype i = 0; i < out.size(); ++i)
        if (out[i] != 0.0f)
            return int(i / SoundQueue::Channels);
    return -1;
}

constexpr double PauseScale = 0.04;         // 250 ms and 5 s become 10 and 200 ms

#ifdef Q_OS_LINUX
// The playback streams with this name at the sound server, -1 when it does not say.
int streamsAtTheServer(const QByteArray &name)
{
    QProcess pactl;
    pactl.start(QStringLiteral("pactl"), {QStringLiteral("list"), QStringLiteral("sink-inputs")});
    if (!pactl.waitForFinished() || pactl.exitStatus() != QProcess::NormalExit || pactl.exitCode() != 0)
        return -1;
    return int(pactl.readAllStandardOutput().count("media.name = \"" + name + '"'));
}
#endif

QMutex complaintsLock;
QStringList threadComplaints;
QtMessageHandler handlerBefore = nullptr;

} // namespace

class TestKitCues : public QObject
{
    Q_OBJECT

private slots:
    void initTestCase() { QVERIFY(m_dir.isValid()); }

    void the_mixer_sums_what_sounds()
    {
        CueMixer mixer;
        QVERIFY2(same(read(mixer, 4), {}), "silent without a cue");
        mixer.add(samples({0.5f, -0.5f, 0.25f, 0.25f, 0.1f, 0.1f}), 0.5f);
        QVERIFY2(same(read(mixer, 1), {0.25f, -0.25f}), "the gain");
        mixer.add(samples({0.5f, 0.5f}), 1.0f);
        QCOMPARE(mixer.bytesAvailable(), 2 * CueMixer::FrameBytes);     // the longest cue counts
        QVERIFY2(same(read(mixer, 8), {0.625f, 0.625f, 0.05f, 0.05f}), "two cues sum, each from its own place");
        QVERIFY2(!mixer.isActive() && mixer.bytesAvailable() == 0, "an ended cue is gone");
        mixer.add(samples({0.9f, -0.9f}), 1.0f);
        mixer.add(samples({0.9f, -0.9f}), 1.0f);
        QVERIFY2(same(read(mixer, 1), {1.0f, -1.0f}), "the sum stays inside -1..1");
        mixer.add(samples({1.0f, 1.0f}), 1.0f);
        for (std::size_t i = 0; i < CueMixer::MaxVoices; ++i)
            mixer.add(samples({0.01f, 0.01f}), 1.0f);
        QVERIFY2(same(read(mixer, 1), {0.16f, 0.16f}), "one cue too many ends the oldest");
    }

    // An output that was slow to start: of the cues that wait, the one that is in time and the newest late one.
    void the_mixer_drops_a_late_backlog()
    {
        CueMixer mixer;
        const QDeadlineTimer late(0);
        mixer.add(samples({0.1f, 0.1f, 0.1f, 0.1f}), 1.0f, late);
        QVERIFY2(same(read(mixer, 1), {0.1f, 0.1f}), "a lone late cue sounds");
        mixer.add(samples({0.5f, 0.5f}), 1.0f, late);
        mixer.add(samples({0.5f, 0.5f}), 1.0f, late);
        mixer.add(samples({0.02f, 0.02f}), 1.0f);
        mixer.add(samples({0.04f, 0.04f}), 1.0f, late);
        QVERIFY2(same(read(mixer, 1), {0.16f, 0.16f}), "late cues with a newer one behind them are dropped, a begun one is not");
        QVERIFY2(!mixer.isActive(), "a dropped cue is gone");
    }

    void a_wav_file_becomes_stereo_samples()
    {
        QString why;
        QVERIFY2(same(stereo({16384, -16384}, 1, 48000, &why), {0.5f, 0.5f, -0.5f, -0.5f}), "a mono file is on both sides");
        QVERIFY2(same(stereo({16384, -8192, 0, 8192}, 2, 48000, &why), {0.5f, -0.25f, 0.0f, 0.25f}), "a stereo file keeps its sides");
        QCOMPARE(why, QString());
        QVERIFY2(same(stereo({16384}, 1, 44100, &why), {}), "another sample rate is refused");
        QVERIFY2(why.contains(QLatin1String("sample rate")), qPrintable(why));
    }

    // CueOutput with a real output, where the machine has one: cues played over each other, two outputs' lives,
    // the second ended while a cue sounds. The samples are zeros: nothing is heard. Everything the cue thread
    // owns must also end there; Qt logs a line about "another thread" when a notifier or a timer does not.
    void the_output_lives_and_dies_on_its_thread()
    {
        const QString path = write(QList<qint16>(2400), 1, 48000);      // 50 ms
        threadComplaints.clear();
        handlerBefore = qInstallMessageHandler([](QtMsgType type, const QMessageLogContext &context, const QString &text) {
            if (text.contains(QLatin1String("another thread")) || text.contains(QLatin1String("different thread"))) {
                const QMutexLocker guard(&complaintsLock);
                threadComplaints.append(text);
            } else if (handlerBefore) {
                handlerBefore(type, context, text);
            }
        });
        for (int life = 0; life < 2; ++life) {
            const std::shared_ptr<CueOutput> output = CueOutput::shared();
            const int cue = output->addCue(path);
            for (int i = 0; i < 10; ++i) {
                output->play(cue, 1.0f);
                QTest::qWait(20);
            }
        }
        qInstallMessageHandler(handlerBefore);
        QCOMPARE(threadComplaints, QStringList());
    }

    // An output that stalls: a cue is heard late and whole, and one that waited too long is never heard, not even
    // the part in the stream's own buffer (the few ms a real server already took may be).
    void a_stalled_output_plays_late_and_never_old()
    {
        const QString path = write(QList<qint16>(5760, 16384), 1, 48000);       // 120 ms at 0.5
        const QList<float> whole(5760 * CueMixer::Channels, 0.5f);
        FakeCueStream *stream = nullptr;
        CueWorker worker([&stream](const QAudioDevice &) {
            auto made = std::make_unique<FakeCueStream>();
            stream = made.get();
            return made;
        }, 50);
        worker.setDevice(QAudioDevice());
        worker.addCue(1, path);
        const auto play = [&] { worker.play(1, 1.0f, QDeadlineTimer(CueOutput::LateMs)); };

        play();
        QTRY_VERIFY2(stream->suspended || stream->drainedAsked >= 2 || !stream->audible, "the running stream is looked at");
        QVERIFY2(!stream->suspended, "suspended before the cue was heard");
        stream->serve();
        QVERIFY2(stream->heard == whole, "a cue on a slow output is heard late and whole");
        stream->heard.clear();
        play();
        stream->serve();
        QVERIFY2(stream->heard == whole, "the cue after it is heard alone");
        QTRY_VERIFY2(stream->suspended, "suspended when nothing sounds");

        stream->heard.clear();
        play();
        QTRY_VERIFY2(!stream->audible, "an output that takes nothing is given up");
        play();
        stream->serve();
        QVERIFY2(!stream->heard.isEmpty() && stream->heard.count(0.0f) == stream->heard.size(),
                 "nothing old is heard when the output comes back");
        QTRY_VERIFY2(stream->suspended, "suspended when the held part is out");
        stream->heard.clear();
        play();
        stream->serve();
        QVERIFY2(stream->heard == whole, "a cue after the stall is heard whole and alone");
    }

    // The output changes while a cue waits: nothing stays connected to the old stream, and the next cue is heard
    // whole and alone.
    void a_changed_output_leaves_nothing_behind()
    {
        const QString path = write(QList<qint16>(5760, 16384), 1, 48000);       // 120 ms at 0.5
        int ghostReads = 0;
        FakeCueStream *stream = nullptr;
        QList<QPointer<QObject>> mixers;
        CueWorker worker([&](const QAudioDevice &) {
            auto made = std::make_unique<FakeCueStream>(&ghostReads);
            stream = made.get();
            mixers.append(&made->mixer());
            return made;
        });
        worker.addCue(1, path);
        for (int change = 0; change < 3; ++change) {
            worker.open(QAudioDevice());
            worker.play(1, 1.0f, QDeadlineTimer(CueOutput::LateMs));    // the first two are cut off, 40 ms held and 80 waiting
        }
        stream->serve();
        QVERIFY2(stream->heard == QList<float>(5760 * CueMixer::Channels, 0.5f), "the cue after two changes is whole and alone");
        QCOMPARE(ghostReads, 0);
        QCOMPARE(mixers.size(), 3);
        QVERIFY2(!mixers[0] && !mixers[1] && mixers[2], "a closed output's mixer is gone");
    }

    // An output that ended with an error is left alone: Qt has freed its stream under the sink. The next output
    // plays again.
    void a_failed_output_is_not_used_again()
    {
        const QString path = write(QList<qint16>(960, 16384), 1, 48000);        // 20 ms at 0.5
        FakeCueStream *stream = nullptr;
        CueWorker worker([&stream](const QAudioDevice &) {
            auto made = std::make_unique<FakeCueStream>();
            stream = made.get();
            return made;
        }, 5);
        worker.addCue(1, path);
        worker.open(QAudioDevice());
        const auto play = [&] { worker.play(1, 1.0f, QDeadlineTimer(CueOutput::LateMs)); };

        play();                                     // it runs, and so does the worker's check
        QVERIFY(!stream->suspended);
        QTest::ignoreMessage(QtWarningMsg, QRegularExpression(QStringLiteral("^ruya-cues: UI sounds are off until the output changes")));
        stream->fail();
        const int asked = stream->drainedAsked;
        stream->suspended = true;
        play();
        QTest::qWait(50);                           // ten checks' time
        QVERIFY2(stream->suspended, "a cue resumed the failed output");
        QCOMPARE(stream->drainedAsked, asked);

        worker.open(QAudioDevice());
        play();
        stream->serve();
        QVERIFY2(stream->heard == QList<float>(960 * CueMixer::Channels, 0.5f), "the next output plays the next cue whole and alone");
    }

    // Ids are the output's own: never 0, never given twice.
    void the_output_numbers_its_cues()
    {
        CueOutput output([](const QAudioDevice &) { return std::unique_ptr<CueStream>(); });
        const QString path = write({1}, 1, 48000);
        const int first = output.addCue(path);
        output.removeCue(first);
        const int second = output.addCue(path);
        QVERIFY(first != 0 && second != 0 && first != second);
    }

    // ---- The connection of the console's own (RUY-2201)

    // The queue between the decoder and the server: every buffer plays the same time after it came.
    void a_buffer_plays_its_lead_after_it_came()
    {
        SoundQueue queue;
        const Clock t0(1h);
        push(queue, 0, 960, 0ms, t0);
        QVERIFY2(queue.waiting() == 0, "closed: it takes nothing");
        queue.setOpen(true);
        QCOMPARE(firstHeard(queue, 480, t0), -1);
        push(queue, 0, 960, 0ms, t0);
        push(queue, 960, 960, 20ms, t0 + 20ms);
        push(queue, 1920, 960, 40ms, t0 + 40ms);
        // The server asks for 10 ms at a time: the lead is its least, 40 ms.
        QCOMPARE(firstHeard(queue, 480, t0 + 25ms), -1);
        QCOMPARE(firstHeard(queue, 480, t0 + 35ms), 240);           // silence up to it, then the first sample
        QCOMPARE(queue.waiting(), 3 * 960 - 240);

        // A server that comes late goes on where the sound would be now.
        SoundQueue late;
        late.setOpen(true);
        push(late, 0, 9600, 0ms, t0);
        QCOMPARE(read(late, 480, t0 + 140ms).first(), sampleAt(4800));
    }

    // A server that asks for more than the lead at once: the lead is longer, and the sound has no hole.
    void a_large_block_has_a_longer_lead()
    {
        SoundQueue queue;
        queue.setOpen(true);
        const Clock t0(1h);
        int holes = 0;
        bool playing = false;
        for (int ms = 0; ms < 2000; ++ms) {
            if (ms % 20 == 0)
                push(queue, ms * 48, 960, std::chrono::milliseconds(ms), t0 + std::chrono::milliseconds(ms));
            if (ms % 50 == 7) {
                const QList<float> heard = read(queue, 2400, t0 + std::chrono::milliseconds(ms));
                holes += playing && heard.contains(0.0f);
                playing = playing || heard.last() != 0.0f;
            }
        }
        QVERIFY(playing);
        QCOMPARE(holes, 0);
    }

    // Stop, pause and seek leave no old sound.
    void a_stop_and_a_jump_leave_no_old_sound()
    {
        SoundQueue queue;
        queue.setOpen(true);
        const Clock t0(1h);
        push(queue, 0, 9600, 0ms, t0);
        QVERIFY(firstHeard(queue, 480, t0 + 40ms) == 0);
        push(queue, 96000, 960, 2000ms, t0 + 50ms);                 // a seek
        QCOMPARE(queue.waiting(), 960);
        QCOMPARE(firstHeard(queue, 480, t0 + 60ms), -1);            // with a lead of its own
        QCOMPARE(read(queue, 480, t0 + 90ms).first(), sampleAt(96000));
        push(queue, 96960, 960, 2021ms, t0 + 91ms);                 // 1 ms of rounding is no jump
        QCOMPARE(queue.waiting(), 480 + 960);
        queue.setOpen(false);
        QCOMPARE(queue.waiting(), 0);
        push(queue, 97920, 960, 2040ms, t0 + 92ms);                 // the decoder's last buffer comes after the stop
        QCOMPARE(queue.waiting(), 0);
        queue.setOpen(true);
        QCOMPARE(firstHeard(queue, 480, t0 + 200ms), -1);
    }

    // Two clocks: the sound is never later than its lead and the slack, and goes on after running empty.
    void the_queue_bounds_how_late_the_sound_is()
    {
        SoundQueue queue;
        queue.setOpen(true);
        const Clock t0(1h);
        push(queue, 0, 960, 0ms, t0);
        read(queue, 480, t0 + 40ms);
        qint64 most = 0;
        for (int i = 1; i < 100; ++i) {                             // a server that reads nothing
            push(queue, i * 960, 960, i * 20ms, t0 + i * 20ms);
            most = std::max(most, queue.waiting());
        }
        QVERIFY2(most <= (40 + 10 + 15 + 20) * 48, qPrintable(QString::number(most)));
        // What is kept is the newest: the oldest sample that waits belongs to the last 100 ms.
        QVERIFY(read(queue, 48, t0 + 2s).first() >= sampleAt(100 * 960 - 4800));

        // A server that misses a turn: the sound is on time again with the next buffer.
        SoundQueue missed;
        missed.setOpen(true);
        for (int i = 0; i < 20; ++i) {
            push(missed, i * 960, 960, i * 20ms, t0 + i * 20ms);
            if (i != 10)
                read(missed, 960, t0 + i * 20ms + 5ms);
        }
        QCOMPARE(read(missed, 960, t0 + 405ms).first(), sampleAt((405 - 40) * 48));

        read(queue, 48000, t0 + 2s);                                // ran empty
        push(queue, 96000, 960, 2000ms, t0 + 3s);
        QCOMPARE(firstHeard(queue, 480, t0 + 3s), -1);
        QCOMPARE(firstHeard(queue, 480, t0 + 3s + 40ms), 0);
    }

    void the_level_is_reached_within_a_block()
    {
        SoundQueue queue;
        queue.setOpen(true);
        const Clock t0(1h);
        const QList<float> ones(9600 * 2, 1.0f);
        queue.setGain(0.5f);
        queue.push(ones.constData(), 9600, 0ms, t0);
        QCOMPARE(read(queue, 480, t0 + 40ms).last(), 0.5f);
        queue.setGain(0.0f);
        const QList<float> down = read(queue, 480, t0 + 50ms);
        QVERIFY(down.first() > 0.49f && down.first() < 0.5f);
        QVERIFY(std::is_sorted(down.crbegin(), down.crend()));
        QCOMPARE(down.last(), 0.0f);
    }

    // No attempt while nothing plays; at once when something does.
    void the_connection_is_made_when_something_plays()
    {
        FakeSoundWorld world;
        {
            const auto connection = std::make_shared<SoundConnection>(world.opener(), PauseScale);
            SoundStream one(connection, QStringLiteral("one"));
            SoundStream two(connection, QStringLiteral("two"));
            QTest::qWait(20);
            QCOMPARE(world.attempts, 0);
            one.setPlaying(true);
            two.setPlaying(true);
            QCOMPARE(world.attempts, 1);
            QTRY_COMPARE(world.live.size(), 2);
            QVERIFY(world.names.contains(QStringLiteral("one")) && world.names.contains(QStringLiteral("two")));
            one.setPlaying(false);
            QCOMPARE(world.names, QStringList(QStringLiteral("two")));
            one.setPlaying(true);
            one.setPlaying(true);
            QCOMPARE(world.opened, 3);
            QCOMPARE(world.attempts, 1);
            two.setPlaying(false);
            one.setPlaying(false);
            world.die();                                            // with nothing playing, nobody asks for it
            QTest::qWait(50);
            QCOMPARE(world.attempts, 1);
        }
        QCOMPARE(world.server, nullptr);
    }

    // The server goes while something plays: at once, then after a pause that doubles up to its longest; a new
    // request does not wait for it; the stream is there again with the server.
    void a_lost_server_is_asked_again_with_pauses()
    {
        FakeSoundWorld world;
        const auto connection = std::make_shared<SoundConnection>(world.opener(), PauseScale);
        SoundStream stream(connection, QStringLiteral("bed"));
        stream.setPlaying(true);
        QTRY_COMPARE(world.live.size(), 1);
        QList<int> pauses;                                          // after each failure: the connection hears of it first
        connect(world.server, &SoundServer::failed, connection.get(), [&] { pauses.append(connection->pauseMs()); });
        world.die();
        QCOMPARE(world.live.size(), 0);
        QTRY_COMPARE(pauses.size(), 8);
        QCOMPARE(pauses, QList<int>({0, 10, 20, 40, 80, 160, 200, 200}));
        QCOMPARE(world.attempts, 8);

        SoundStream trailer(connection, QStringLiteral("trailer"));
        trailer.setPlaying(true);
        QCOMPARE(world.attempts, 9);                                // at once
        world.mode = FakeSoundWorld::Up;
        QTRY_COMPARE(world.live.size(), 2);
        QCOMPARE(world.opened, 3);

        // One that fails as soon as it is there is not asked without a pause; one that lasted is.
        world.die();
        QVERIFY(connection->pauseMs() > 0);
        world.mode = FakeSoundWorld::Up;
        QTRY_COMPARE(world.live.size(), 2);
        QTest::qWait(int(SoundConnection::LongestPauseMs * PauseScale) + 20);
        world.die();
        QCOMPARE(connection->pauseMs(), 0);

        stream.setPlaying(false);
        trailer.setPlaying(false);
        const int attempts = world.attempts;
        QTest::qWait(50);
        QCOMPARE(world.attempts, attempts);
    }

    void the_connection_ends_in_every_state_data()
    {
        QTest::addColumn<int>("mode");
        QTest::addColumn<bool>("wait");
        QTest::newRow("connecting") << int(FakeSoundWorld::Hangs) << false;
        QTest::newRow("no answer") << int(FakeSoundWorld::Hangs) << true;
        QTest::newRow("an answer on its way") << int(FakeSoundWorld::Up) << false;
        QTest::newRow("ready") << int(FakeSoundWorld::Up) << true;
        QTest::newRow("between attempts") << int(FakeSoundWorld::Refuses) << true;
    }
    void the_connection_ends_in_every_state()
    {
        QFETCH(int, mode);
        QFETCH(bool, wait);
        FakeSoundWorld world;
        world.mode = decltype(world.mode)(mode);
        {
            SoundStream stream(std::make_shared<SoundConnection>(world.opener(), PauseScale), QStringLiteral("s"));
            stream.setPlaying(true);
            if (wait)
                QTest::qWait(30);
        }                                                           // the stream, and with it the connection
        QVERIFY(!world.server && world.live.isEmpty() && world.disconnects > 0);
        const int attempts = world.attempts;
        QTest::qWait(30);
        QCOMPARE(world.attempts, attempts);
    }

    // The machine's own sound server, if it has one: connected, played to and left, while a stream still plays. The
    // samples are zeros. It catches a crash and no more: what stays at the server is the next test's.
    void the_real_server_is_left_in_order()
    {
        for (int life = 0; life < 3; ++life) {
            SoundStream stream(SoundConnection::shared(), QStringLiteral("Test"));
            stream.setPlaying(true);
            const QList<float> silence(9600 * 2);
            stream.queue()->push(silence.constData(), 9600, 0ms, std::chrono::steady_clock::now());
            QTest::qWait(life * 60);
        }
    }

#ifdef Q_OS_LINUX
    // The server answers for a new stream after some 50 ms. A stream that ended before that stayed there for good.
    // CI runs this under scripts/with-sound-server.sh, which says that there is a server: then it never skips.
    void a_stream_ended_early_does_not_stay_at_the_server()
    {
        if (!qEnvironmentVariableIsSet("RUYA_TEST_SOUND_SERVER"))
            QSKIP("needs a sound server: bash scripts/with-sound-server.sh tst_kitcues");
        const auto connection = SoundConnection::shared();
        SoundStream first(connection, QStringLiteral("First"));
        first.setPlaying(true);
        QTRY_COMPARE(streamsAtTheServer("First"), 1);           // connected, so each of these is asked for at once
        for (const int ms : {0, 20, 50}) {
            for (int i = 0; i < 10; ++i) {
                SoundStream ended(connection, QStringLiteral("Ended"));
                ended.setPlaying(true);
                QTest::qWait(ms);
            }
        }
        SoundStream last(connection, QStringLiteral("Last"));
        last.setPlaying(true);
        QTRY_COMPARE(streamsAtTheServer("Last"), 1);            // the server has come to all that was asked before
        QTRY_COMPARE(streamsAtTheServer("Ended"), 0);
        QCOMPARE(streamsAtTheServer("First"), 1);
    }
#endif

private:
    // A WAV file with these samples, in place of the one before.
    QString write(const QList<qint16> &list, quint16 channels, quint32 rate)
    {
        const QString path = m_dir.filePath(QStringLiteral("cue.wav"));
        QFile file(path);
        if (!file.open(QIODevice::WriteOnly) || file.write(cueWav(list, channels, rate)) <= 0)
            qFatal("cannot write %s", qPrintable(path));
        return path;
    }
    QList<float> stereo(const QList<qint16> &list, quint16 channels, quint32 rate, QString *why)
    {
        CueFile::Wav wav;
        return CueFile::read(write(list, channels, rate), &wav, why) ? CueFile::stereo(wav) : QList<float>();
    }

    QTemporaryDir m_dir;
};

QTEST_MAIN(TestKitCues)
#include "tst_kitcues.moc"
