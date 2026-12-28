// RuyaKitCues (ADR-015 A4.3 amendments; RUY-2200, RUY-2201, RUY-2220): the sound of the console's own programs, tested
// without QML and without hearing anything. CueFile reads a WAV, CueMixer sums the cues that sound, CueOutput plays
// them; SoundQueue holds a player's decoded sound; SoundConnection is the process's connection to the sound server
// (played by FakeSoundServer.h). The QML types over them, SoundCue and PlayerSound, are tested in the shell.
#include "CueFile.h"
#include "CueMixer.h"
#include "CueOutput.h"
#include "CueWav.h"
#include "FakeSoundServer.h"
#include "SoundConnection.h"
#include "SoundQueue.h"

#include <QFile>
#include <QMutex>
#include <QProcess>
#include <QSignalSpy>
#include <QStringList>
#include <QTemporaryDir>
#include <QTest>

#include <utility>

namespace {

QList<float> read(CueMixer &mixer, int frames)
{
    QList<float> out(frames * CueMixer::Channels, -1.0f);
    out.resize(mixer.read(out.data(), frames, {}) * CueMixer::Channels);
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
// What `pactl list sink-inputs` says, null when the sound server does not answer.
QByteArray sinkInputs()
{
    QProcess pactl;
    pactl.start(QStringLiteral("pactl"), {QStringLiteral("list"), QStringLiteral("sink-inputs")});
    if (!pactl.waitForFinished() || pactl.exitStatus() != QProcess::NormalExit || pactl.exitCode() != 0)
        return {};
    return pactl.readAllStandardOutput() + '\n';
}

QByteArray named(const QByteArray &name) { return "media.name = \"" + name + '"'; }

// The playback streams with this name at the sound server, -1 when it does not say.
int streamsAtTheServer(const QByteArray &name)
{
    const QByteArray all = sinkInputs();
    return all.isEmpty() ? -1 : int(all.count(named(name)));
}

// What the sound server says about the one with this name, from its number on.
QByteArray sinkInput(const QByteArray &name)
{
    const QByteArray all = sinkInputs();
    const qsizetype at = all.indexOf(named(name));
    if (at < 0)
        return {};
    const qsizetype from = all.lastIndexOf("Sink Input #", at);
    return all.mid(from, at - from);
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
        QVERIFY2(same(read(mixer, 8), {0.625f, 0.625f, 0.05f, 0.05f}), "two cues sum, each from its own place, as long as the longest");
        QVERIFY2(!mixer.isActive() && read(mixer, 1).isEmpty(), "an ended cue is gone");
        QCOMPARE(mixer.pulled(), 3);
        mixer.add(samples({0.9f, -0.9f}), 1.0f);
        mixer.add(samples({0.9f, -0.9f}), 1.0f);
        QVERIFY2(same(read(mixer, 1), {1.0f, -1.0f}), "the sum stays inside -1..1");
        mixer.add(samples({1.0f, 1.0f}), 1.0f);
        for (qsizetype i = 0; i < CueMixer::MaxVoices; ++i)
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

    // CueOutput with a real output, where the machine has one: cues played over each other, two outputs' lives, the
    // second ended while a cue sounds. The samples are zeros: nothing is heard. Qt logs a line about "another thread"
    // when a notifier or a timer is used or ends on the wrong one (the fault that hung the shell, RUY-2198).
    void the_real_output_lives_and_dies_in_order()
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

    // The stream is there before the first cue, and paused. An output that stalls: a cue is heard late and whole, and
    // one that waited too long is never heard, not even the part the output held (what a real server's sound card
    // already took may be).
    void a_stalled_output_plays_late_and_never_old()
    {
        const QString path = write(QList<qint16>(5760, 16384), 1, 48000);       // 120 ms at 0.5
        const QList<float> whole(5760 * CueMixer::Channels, 0.5f);
        FakeSoundWorld world;
        CueOutput output(std::make_shared<SoundConnection>(world.opener(), PauseScale), 50);
        const int cue = output.addCue(path);
        const int brief = output.addCue(write(QList<qint16>(960, 16384), 1, 48000, QStringLiteral("brief.wav")));
        QTRY_COMPARE(world.live.size(), 1);
        QVERIFY(world.live.first()->paused);

        output.play(brief, 1.0f);
        QTRY_VERIFY(!world.live.first()->paused);                   // its file is read
        QTRY_VERIFY2(world.live.first()->paused || world.live.first()->drainedAsked >= 2, "the running stream is looked at");
        QVERIFY2(!world.live.first()->paused, "paused before the cue was heard");
        world.serve();
        QVERIFY2(world.heard == QList<float>(960 * CueMixer::Channels, 0.5f), "a cue on a slow output is heard late and whole");
        world.heard.clear();
        output.play(cue, 1.0f);
        world.serve();
        QVERIFY2(world.heard == whole, "the cue after it is heard alone");
        QTRY_VERIFY2(world.live.first()->paused, "paused when nothing sounds");
        QCOMPARE(world.opened, 1);

        world.heard.clear();
        output.play(cue, 1.0f);
        QVERIFY(!world.live.first()->paused && !world.live.first()->held.isEmpty());
        QTRY_COMPARE(world.opened, 2);                              // an output that takes nothing is given up
        QCOMPARE(world.live.size(), 1);
        QVERIFY(world.live.first()->paused);
        output.play(cue, 1.0f);
        world.serve();
        QVERIFY2(world.heard == whole, "a cue after the stall is heard whole and alone");
    }

    // The output changes or its server restarts, while a cue sounds and while one waits: the first does not go on
    // there, the other and the next are heard whole and alone.
    void a_changed_output_leaves_nothing_behind()
    {
        const QList<float> whole(5760 * CueMixer::Channels, 0.5f);
        FakeSoundWorld world;
        CueOutput output(std::make_shared<SoundConnection>(world.opener(), PauseScale));
        const int cue = output.addCue(write(QList<qint16>(5760, 16384), 1, 48000));     // 120 ms at 0.5
        QTRY_COMPARE(world.live.size(), 1);
        output.play(cue, 1.0f);
        QTRY_VERIFY(!world.live.first()->held.isEmpty());           // 40 ms held and 80 waiting
        for (int change = 0; change < 2; ++change) {
            world.die();
            QVERIFY(world.live.isEmpty());
            world.mode = FakeSoundWorld::Up;
            QTRY_COMPARE(world.live.size(), 1);
            output.play(cue, 1.0f);
        }
        world.serve();
        QVERIFY2(world.heard == whole, "the cue after two changes is whole and alone");

        world.heard.clear();
        world.die();
        world.mode = FakeSoundWorld::Up;
        output.play(cue, 1.0f);
        QTRY_COMPARE(world.live.size(), 1);
        world.serve();
        QVERIFY2(world.heard == whole, "a cue asked for during the change is heard after it");
    }

    // No server for longer than a cue may wait: nobody asks for it any more, and the cue is not heard when it is back.
    // The next cue asks at once.
    void a_cue_does_not_wait_for_a_server_that_stays_away()
    {
        FakeSoundWorld world;
        world.mode = FakeSoundWorld::Refuses;
        const auto connection = std::make_shared<SoundConnection>(world.opener(), PauseScale);
        CueOutput output(connection, 20);
        const int cue = output.addCue(write(QList<qint16>(960, 16384), 1, 48000));      // 20 ms at 0.5
        QSignalSpy failures(world.server, &SoundServer::failed);
        output.play(cue, 1.0f);
        QTRY_VERIFY(world.attempts > 2);
        // Every attempt is answered and none waits: not a quiet time, which a loaded PC has with one still to come.
        QTRY_VERIFY2(failures.size() == world.attempts && connection->pauseMs() == -1, "asked for good");
        const int attempts = world.attempts;
        QTest::qWait(300);                                          // the pauses are 200 ms at most
        QCOMPARE(world.attempts, attempts);
        world.mode = FakeSoundWorld::Up;
        output.play(cue, 1.0f);
        QCOMPARE(world.attempts, attempts + 1);
        QTRY_COMPARE(world.live.size(), 1);
        world.serve();
        QVERIFY2(world.heard == QList<float>(960 * CueMixer::Channels, 0.5f), "the old cue is heard with the new one");
    }

    // A cue asked for while its file is still being read sounds when it is; one removed in that time does not.
    void a_cue_sounds_as_soon_as_its_file_is_read()
    {
        FakeSoundWorld world;
        CueOutput output(std::make_shared<SoundConnection>(world.opener(), PauseScale));
        const QString path = write(QList<qint16>(960, 16384), 1, 48000);
        const int removed = output.addCue(path);
        const int cue = output.addCue(path);
        output.play(removed, 1.0f);
        output.play(cue, 0.5f);
        output.removeCue(removed);
        QTRY_VERIFY((world.serve(), !world.heard.isEmpty()));
        QVERIFY(world.heard == QList<float>(960 * CueMixer::Channels, 0.25f));
        output.removeCue(cue);
        output.play(cue, 1.0f);
        world.serve();
        QCOMPARE(world.heard.size(), 960 * CueMixer::Channels);
    }

    // Ids are the output's own: never 0, never given twice.
    void the_output_numbers_its_cues()
    {
        FakeSoundWorld world;
        CueOutput output(std::make_shared<SoundConnection>(world.opener()));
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
            SoundStream one(connection, QStringLiteral("one"), std::make_shared<CueMixer>());
            SoundStream two(connection, QStringLiteral("two"), std::make_shared<CueMixer>());
            QTest::qWait(20);
            QCOMPARE(world.attempts, 0);
            one.play();
            two.play();
            QCOMPARE(world.attempts, 1);
            QTRY_COMPARE(world.live.size(), 2);
            QVERIFY(world.names().contains(QStringLiteral("one")) && world.names().contains(QStringLiteral("two")));
            one.close();
            QCOMPARE(world.names(), QStringList(QStringLiteral("two")));
            one.play();
            one.play();
            QCOMPARE(world.opened, 3);
            QCOMPARE(world.attempts, 1);
            two.close();
            one.close();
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
        SoundStream stream(connection, QStringLiteral("bed"), std::make_shared<CueMixer>());
        stream.play();
        QTRY_COMPARE(world.live.size(), 1);
        // The pauses are 200 ms at most, less than a loaded PC may take between two lines here. So what has to come
        // before the next attempt, or before the connection has lasted, is done as the signal comes.
        SoundStream trailer(connection, QStringLiteral("trailer"), std::make_shared<CueMixer>());
        QList<int> pauses;                                          // after each failure: the connection hears of it first
        QList<int> attempts;                                        // before and after the trailer asks
        connect(world.server, &SoundServer::failed, connection.get(), [&] {
            pauses.append(connection->pauseMs());
            if (pauses.size() == 8) {
                attempts.append(world.attempts);
                trailer.play();
                attempts.append(world.attempts);
                world.mode = FakeSoundWorld::Up;
            }
        });
        int liveAsItDied = 0;
        int openedAsItDied = 0;
        connect(world.server, &SoundServer::ready, connection.get(), [&] {
            liveAsItDied = world.live.size();
            openedAsItDied = world.opened;
            world.die();
            world.mode = FakeSoundWorld::Up;
        }, Qt::SingleShotConnection);
        world.die();
        QCOMPARE(world.live.size(), 0);
        // The ninth is the one that fails as soon as it is there: it is not asked without a pause.
        QTRY_COMPARE(pauses.size(), 9);
        QCOMPARE(pauses, QList<int>({0, 10, 20, 40, 80, 160, 200, 200, 200}));
        QCOMPARE(attempts, QList<int>({8, 9}));                     // at once
        QCOMPARE(liveAsItDied, 2);
        QCOMPARE(openedAsItDied, 3);

        // One that lasted is asked at once.
        QTRY_COMPARE(world.live.size(), 2);
        QTest::qWait(int(SoundConnection::LongestPauseMs * PauseScale) + 20);
        world.die();
        QCOMPARE(connection->pauseMs(), 0);

        stream.close();
        trailer.close();
        const int asked = world.attempts;
        QTest::qWait(50);
        QCOMPARE(world.attempts, asked);
    }

    // A stream that is only paused is there before its first sound, and again after its server restarted. While the
    // server is away nobody keeps asking for its sake.
    void a_paused_stream_asks_no_more_than_once()
    {
        FakeSoundWorld world;
        const auto connection = std::make_shared<SoundConnection>(world.opener(), PauseScale);
        SoundStream stream(connection, QStringLiteral("cues"), std::make_shared<CueMixer>());
        stream.pause();
        QTRY_COMPARE(world.live.size(), 1);
        QVERIFY(world.live.first()->paused);
        stream.play();
        QVERIFY(!world.live.first()->paused);
        stream.pause();
        QVERIFY(world.live.first()->paused);
        QCOMPARE(world.opened, 1);

        QTest::qWait(int(SoundConnection::LongestPauseMs * PauseScale) + 20);
        world.die();
        QCOMPARE(connection->pauseMs(), 0);
        world.mode = FakeSoundWorld::Up;
        QTRY_COMPARE(world.live.size(), 1);

        QTest::qWait(int(SoundConnection::LongestPauseMs * PauseScale) + 20);
        const int attempts = world.attempts;
        QSignalSpy failures(world.server, &SoundServer::failed);
        world.die();                                                // and stays away
        QTRY_COMPARE(failures.size(), 2);                           // it went, and the one attempt was refused
        QTest::qWait(50);
        QCOMPARE(world.attempts, attempts + 1);
        stream.play();
        QCOMPARE(world.attempts, attempts + 2);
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
            SoundStream stream(std::make_shared<SoundConnection>(world.opener(), PauseScale), QStringLiteral("s"),
                               std::make_shared<CueMixer>());
            stream.play();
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
            const auto queue = std::make_shared<SoundQueue>();
            queue->setOpen(true);
            SoundStream stream(SoundConnection::shared(), QStringLiteral("Test"), queue);
            stream.play();
            const QList<float> silence(9600 * 2);
            queue->push(silence.constData(), 9600, 0ms, std::chrono::steady_clock::now());
            QTest::qWait(life * 60);
        }
    }

    // The real stream, as the cues use it: made paused, it plays a sound to its end once it runs, says so, and plays the
    // next one after it ran empty. Zeros again.
    void a_real_stream_plays_every_sound_to_its_end()
    {
        const std::unique_ptr<SoundServer> server = openSoundServer();
        bool ready = false, failed = false;
        connect(server.get(), &SoundServer::ready, this, [&ready] { ready = true; });
        connect(server.get(), &SoundServer::failed, this, [&failed] { failed = true; });
        server->connectToServer();
        QTRY_VERIFY(ready || failed);
        if (!ready && !qEnvironmentVariableIsSet("RUYA_TEST_SOUND_SERVER"))
            QSKIP("this machine has no sound output");
        QVERIFY(ready);
        const auto mixer = std::make_shared<CueMixer>();
        const CueMixer::Samples sound = samples(QList<float>(4800 * CueMixer::Channels));       // 100 ms
        std::unique_ptr<SoundServer::Stream> stream = server->open(QStringLiteral("Test"), mixer, true);
        QTest::qWait(100);
        mixer->add(sound, 1.0f);
        stream->setPaused(false);
        for (int i = 0; i < 3; ++i) {
            stream->wake();
#ifdef Q_OS_LINUX
            QVERIFY(!stream->isDrained());                          // the server has the first of it, and has not said more
#endif
            QTRY_VERIFY(!mixer->isActive());
            QTRY_VERIFY(stream->isDrained());
            stream->setPaused(true);
            stream->setPaused(false);
            mixer->add(sound, 1.0f);
        }
        QVERIFY(!failed);
        // The connection is over and the stream's owner does not know yet.
        stream->wake();
        server->disconnectFromServer();
        stream->wake();
        stream->isDrained();
        stream->setPaused(true);
        stream.reset();
    }

#ifdef Q_OS_LINUX
    // The server answers for a new stream after some 50 ms. A stream that ended before that stayed there for good.
    // CI runs this under scripts/with-sound-server.sh, which says that there is a server: then it never skips.
    void a_stream_ended_early_does_not_stay_at_the_server()
    {
        if (!qEnvironmentVariableIsSet("RUYA_TEST_SOUND_SERVER"))
            QSKIP("needs a sound server: bash scripts/with-sound-server.sh tst_kitcues");
        const auto connection = SoundConnection::shared();
        SoundStream first(connection, QStringLiteral("First"), std::make_shared<CueMixer>());
        first.play();
        QTRY_COMPARE(streamsAtTheServer("First"), 1);           // connected, so each of these is asked for at once
        for (const int ms : {0, 20, 50}) {
            for (int i = 0; i < 10; ++i) {
                SoundStream ended(connection, QStringLiteral("Ended"), std::make_shared<CueMixer>());
                ended.play();
                QTest::qWait(ms);
            }
        }
        SoundStream last(connection, QStringLiteral("Last"), std::make_shared<CueMixer>());
        last.play();
        QTRY_COMPARE(streamsAtTheServer("Last"), 1);            // the server has come to all that was asked before
        QTRY_COMPARE(streamsAtTheServer("Ended"), 0);
        QCOMPARE(streamsAtTheServer("First"), 1);
    }

    // The cues' stream at the real server: there before the first cue, running for a cue, and paused again after it
    // because the server says that it has played all of it. A stream that never said so would be given up for a new one.
    void the_cues_stream_is_paused_at_the_server_after_a_cue()
    {
        if (!qEnvironmentVariableIsSet("RUYA_TEST_SOUND_SERVER"))
            QSKIP("needs a sound server: bash scripts/with-sound-server.sh tst_kitcues");
        CueOutput output(SoundConnection::shared(), 100);
        const int cue = output.addCue(write(QList<qint16>(480), 1, 48000));     // 10 ms, shorter than any buffer
        QTRY_VERIFY(sinkInput("UI sounds").contains("Corked: yes"));
        const QByteArray stream = sinkInput("UI sounds").split('\n').first();
        for (int i = 0; i < 3; ++i) {
            output.play(cue, 1.0f);
            QTRY_VERIFY(sinkInput("UI sounds").contains("Corked: no"));
            QTRY_VERIFY(sinkInput("UI sounds").contains("Corked: yes"));
        }
        QCOMPARE(sinkInput("UI sounds").split('\n').first(), stream);           // its number
    }
#endif

private:
    // A WAV file with these samples, in place of the one before.
    QString write(const QList<qint16> &list, quint16 channels, quint32 rate, const QString &name = QStringLiteral("cue.wav"))
    {
        const QString path = m_dir.filePath(name);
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
