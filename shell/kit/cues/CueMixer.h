#pragma once

#include "SoundSource.h"

#include <QDeadlineTimer>
#include <QList>

#include <memory>
#include <mutex>

// The UI cues that sound now, summed into one stream (RUY-2198). It gives samples only while a cue sounds, so the
// server knows what is silence and does not queue the next cue behind it. Any thread.
class CueMixer : public SoundSource
{
public:
    using Samples = std::shared_ptr<const QList<float>>;   // interleaved stereo

    static constexpr qsizetype MaxVoices = 16;           // one more start ends the oldest

    // Starts a cue at `gain` (linear) over whatever already sounds. When the reader first asks for it after
    // `startBy` (an output that was slow to open or to run) and a newer cue waits too, it is dropped: a backlog
    // of cues never sounds all at once, and a lone late cue still does.
    void add(const Samples &samples, float gain, QDeadlineTimer startBy = QDeadlineTimer::Forever);
    void clear();
    bool isActive() const;
    // Frames read so far: how a caller sees whether the reader goes on.
    qint64 pulled() const;

    qint64 read(float *out, qint64 frames, Time now) override;
    // A cue that had begun is over; one that waits sounds at the next server.
    void lost() override;

private:
    void dropLate();

    struct Voice
    {
        Samples samples;
        float gain;
        qsizetype at;      // the next sample, always a whole frame
        QDeadlineTimer startBy;
    };
    mutable std::mutex m_mutex;
    QList<Voice> m_voices;
    qint64 m_pulled = 0;
};
