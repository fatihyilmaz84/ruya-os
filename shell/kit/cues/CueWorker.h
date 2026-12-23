#pragma once

#include "CueMixer.h"
#include "CueStream.h"

#include <QAudioDevice>
#include <QDeadlineTimer>
#include <QHash>
#include <QTimer>

#include <memory>

// CueOutput's half on the thread "ruya-cues": every member is used on that thread only.
//
// The stream runs while a cue sounds and is suspended within about a second after. An output that is slow to wake keeps
// it running, so the cue is heard late instead of never; one that takes nothing for StallChecks checks loses what
// waits, so a cue is never heard long after its moment. One that ended with an error is left alone until the next
// open() (CueStream::failed).
class CueWorker : public QObject
{
    Q_OBJECT

public:
    // How often a running stream is looked at, and so the least it runs on after the last cue: longer than its
    // buffer plus the output's own latency, so suspending never cuts a cue's tail.
    static constexpr int CheckMs = 500;
    static constexpr int StallChecks = 6;       // in a row without progress: about 3 s

    explicit CueWorker(CueStream::Opener opener = openCueStream, int checkMs = CheckMs);
    ~CueWorker() override;

    void setDevice(const QAudioDevice &device);     // opens it, unless it is the one that is open
    void open(const QAudioDevice &device);          // in place of the open one; what waited there is dropped
    void addCue(int id, const QString &path);
    void removeCue(int id);
    void play(int id, float gain, QDeadlineTimer startBy);

private:
    void close();
    void check();
    void setStalled(bool stalled);

    const CueStream::Opener m_opener;
    QHash<int, CueMixer::Samples> m_cues;
    QAudioDevice m_device;
    QTimer m_check{this};                   // runs while the stream does, but for a stalled one
    qint64 m_pulled = 0;                    // the stream's mixer's count at the last check
    int m_stalls = 0;                       // checks in a row at which the output had taken nothing more
    bool m_stalled = false;                 // given up: the stream is silent until it has drained
    bool m_failed = false;                  // the stream ended with an error and is not used again
    std::unique_ptr<CueStream> m_stream;
};
