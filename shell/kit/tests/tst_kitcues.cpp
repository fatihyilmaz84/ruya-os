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

#include <QFile>
#include <QMutex>
#include <QPointer>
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
