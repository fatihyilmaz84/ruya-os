#pragma once

#include "CueMixer.h"
#include "SoundConnection.h"

#include <QDeadlineTimer>
#include <QHash>
#include <QList>
#include <QObject>
#include <QString>
#include <QThreadPool>
#include <QTimer>

#include <memory>

// Plays the UI cues of the shell (RUY-2198) and, through the app host, of an app (RUY-2200): one mixer, and one stream
// for all of them on the process's own connection to the sound server (SoundConnection, which says why it is not
// Qt's). The server's thread reads the mixer, so a busy GUI thread never breaks up a cue; the files are read on
// a thread of their own.
//
// The stream is there from the start, so a cue does not wait for it. It is paused within about a second after the last
// cue: something plays only while something sounds. An output that is slow to wake keeps it running, so the cue is
// heard late instead of never; when the output takes nothing for StallChecks checks, the stream is dropped with all
// that waits and a new one is opened, so a cue is never heard long after its moment.
//
// Why not QSoundEffect: it opens through the same call as QAudioSink, and its engine can destroy a finished cue on
// the audio thread and hang the program (QTBUG-151895, QTBUG-152329; ADR-015 A4.3 amendment).
class CueOutput : public QObject
{
    Q_OBJECT

public:
    static constexpr int LateMs = 100;
    // How often a running stream is looked at, and so the least it runs on after the last cue.
    static constexpr int CheckMs = 500;
    static constexpr int StallChecks = 6;       // in a row without progress: about 3 s

    // The process's one output, made on first use (its connection with `opener`) and gone with its last user.
    static std::shared_ptr<CueOutput> shared(const SoundServer::Opener &opener = openSoundServer);

    explicit CueOutput(std::shared_ptr<SoundConnection> connection, int checkMs = CheckMs);
    ~CueOutput() override;

    // Reads `path` (a file or ":/...") on the reader's thread; the new cue's id, never 0 and never used again.
    int addCue(const QString &path);
    void removeCue(int id);
    // Sounds cue `id` at `gain` (linear) over whatever sounds already, as soon as its file is read; nothing for an id
    // that has no cue. While the output is slow to start, only the newest of the cues that wait longer than
    // LateMs sounds; after about 3 s (StallChecks) none of them does.
    void play(int id, float gain);

private:
    struct Asked
    {
        float gain;
        QDeadlineTimer startBy;
    };

    void onRead(int id, const CueMixer::Samples &samples);
    void sound(const CueMixer::Samples &samples, const Asked &asked);
    void check();

    const std::shared_ptr<CueMixer> m_mixer = std::make_shared<CueMixer>();
    SoundStream m_stream;
    QHash<int, CueMixer::Samples> m_cues;
    QHash<int, QList<Asked>> m_reading;     // the cues whose file is being read, and what was asked of them since
    int m_lastId = 0;
    QTimer m_check{this};                   // runs while the stream does
    qint64 m_pulled = 0;                    // the mixer's count at the last check
    int m_stalls = 0;                       // checks in a row at which the output had taken nothing more
    QThreadPool m_reader;                   // one thread: the files are read in order
};
