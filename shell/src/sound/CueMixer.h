#pragma once

#include <QDeadlineTimer>
#include <QIODevice>
#include <QList>

#include <memory>
#include <vector>

// The UI cues that sound now, summed into one stream (RUY-2198): interleaved float stereo at
// SoundTheme::CueSampleRate, pulled by CueOutput's QAudioSink. It has data only while a cue sounds, so the
// sink's buffer runs empty between cues and the next one is not queued behind silence.
// Not thread-safe: it lives on one thread, CueOutput's, with the sink that reads it.
class CueMixer : public QIODevice
{
public:
    using Samples = std::shared_ptr<const QList<float>>;   // interleaved stereo

    static constexpr int Channels = 2;
    static constexpr qint64 FrameBytes = Channels * qint64(sizeof(float));
    static constexpr std::size_t MaxVoices = 16;           // one more start ends the oldest

    explicit CueMixer(QObject *parent = nullptr);

    // Starts a cue at `gain` (linear) over whatever already sounds. When the reader first asks for it after
    // `startBy` (an output that was slow to open or to run) and a newer cue waits too, it is dropped: a backlog
    // of cues never sounds all at once, and a lone late cue still does.
    void add(const Samples &samples, float gain, QDeadlineTimer startBy = QDeadlineTimer::Forever);
    void clear() { m_voices.clear(); }
    bool isActive() const { return !m_voices.empty(); }
    // Bytes read so far: how a caller sees whether the reader goes on.
    qint64 pulled() const { return m_pulled; }

    bool isSequential() const override { return true; }
    qint64 bytesAvailable() const override;

protected:
    qint64 readData(char *data, qint64 maxSize) override;
    qint64 writeData(const char *, qint64) override { return -1; }

private:
    void dropLate();

    struct Voice
    {
        Samples samples;
        float gain;
        qsizetype at;      // the next sample, always a whole frame
        QDeadlineTimer startBy;
    };
    std::vector<Voice> m_voices;
    qint64 m_pulled = 0;
};
