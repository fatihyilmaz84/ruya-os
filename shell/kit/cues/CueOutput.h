#pragma once

#include "CueStream.h"

#include <QMediaDevices>
#include <QObject>
#include <QString>
#include <QThread>

#include <memory>

class CueWorker;

// Plays the UI cues of the shell (RUY-2198) and, through the app host, of an app (RUY-2200): one audio stream for
// all of them, on a thread of its own.
//
// Why not QSoundEffect: its engine can destroy a finished cue on the audio thread (QTBUG-151895, QTBUG-152329;
// fixed in Qt 6.12.2; ADR-015 A4.3 amendment, point 7, says when this goes again).
// QRtAudioEngine::audioCallback keeps a reference to the voice after it has told the GUI thread that it ended;
// when the GUI thread drops its references first, the voice and the QSocketNotifier in it die on PulseAudio's
// thread. The notifier stays registered in the GUI thread's event loop with a closed descriptor, and the loop
// never returns: the console hung until its watchdog killed it.
//
// Here the QAudioSink (CueStream), the mixer it reads and the samples are made, used and destroyed on the one thread
// "ruya-cues" (CueWorker); this object only posts to it. So opening an output never blocks the GUI thread, and
// a busy GUI thread never breaks up a cue. The stream is suspended while nothing sounds.
class CueOutput : public QObject
{
    Q_OBJECT

public:
    // The process's one output, made on first use (with `opener`) and gone with its last user. GUI thread only.
    static std::shared_ptr<CueOutput> shared(const CueStream::Opener &opener = openCueStream);

    explicit CueOutput(const CueStream::Opener &opener);
    ~CueOutput() override;

    // Reads `path` (a file or ":/...") on the cue thread; the new cue's id, never 0 and never used again.
    int addCue(const QString &path);
    void removeCue(int id);
    // Sounds cue `id` at `gain` (linear) over whatever sounds already; nothing for an id that has no cue. While
    // the output is slow to start, only the newest of the cues that wait longer than LateMs sounds; after about
    // 3 s (CueWorker::StallChecks) none of them does.
    void play(int id, float gain);

    static constexpr int LateMs = 100;

    // The object on the cue thread, which dies there with this one (tests).
    QObject *worker() const;

private:
    QMediaDevices m_devices;
    QThread m_thread;
    CueWorker *m_worker;       // lives on m_thread, which deletes it when it ends
    int m_lastId = 0;
};
